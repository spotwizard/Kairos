// 以 Node 模擬 Photoshop 的 DOM，執行 afterraw.sh 實際產生的 Photoshop JavaScript，
// 檢查「[不輸出]」圖層的位置、順序，以及 PSD／FB／IG 三者各自看到的圖層狀態。
// 用法：node photoshop_sim.js <產生的 JS 檔> <情境：create | existing | noso>
// 這只是對邏輯與順序的模擬，不能取代 Photoshop 實機驗證。
'use strict';
const vm = require('vm');
const fs = require('fs');
const assert = require('assert');

const [jsPath, scenario] = process.argv.slice(2);
const code = fs.readFileSync(jsPath, 'utf8');
const PREFIX = '[不輸出]';
const GUIDE_NAME = PREFIX + ' IG靜音圖示';

function px(v) { return { value: v, as() { return v; } }; }
const isGuide = (l) => l.name.indexOf(PREFIX) === 0;

class Layer {
    constructor(name, kind) {
        this.name = name; this.typename = 'ArtLayer'; this.kind = kind || 'NORMAL';
        this.visible = true; this.opacity = 100; this.x = 0; this.y = 0;
        this.store = null; this.owner = null; this.fillInfo = null;
    }
    get bounds() {
        const w = this.store ? this.store.w : this.owner.w;
        const h = this.store ? this.store.h : this.owner.h;
        return [px(this.x), px(this.y), px(this.x + w), px(this.y + h)];
    }
    translate(dx, dy) { this.x += dx; this.y += dy; }
    remove() { const i = this.owner.layers.indexOf(this); if (i >= 0) this.owner.layers.splice(i, 1); }
    move(target, placement) {
        if (target === this) return;
        const doc = this.owner;
        this.remove();
        if (target instanceof Doc && placement === 'PLACEATBEGINNING') { doc.layers.unshift(this); return; }
        if (target instanceof Doc && placement === 'PLACEATEND') { doc.layers.push(this); return; }
        if (target instanceof Layer && placement === 'PLACEBEFORE') { doc.layers.splice(doc.layers.indexOf(target), 0, this); return; }
        throw new Error('模擬器不支援的 move：' + placement);
    }
}

class Selection {
    constructor(doc) { this.doc = doc; this.points = null; }
    select(points) { this.points = points; }
    fill(color) { this.doc.activeLayer.fillInfo = { points: this.points, color }; }
    deselect() { this.points = null; }
}

const outputs = {};          // 輸出路徑 → 輸出當下的圖層狀態
const psdOnDisk = { saves: 0, soGuideVisible: null };
const canvasResizes = [];     // resizeCanvas 的錨點
const samplerPoints = [];     // 取色位置
let app;

class Doc {
    constructor(name, w, h) {
        this.name = name; this.w = w; this.h = h; this.layers = []; this.activeLayer = null;
        this.parentLayer = null; this.selection = new Selection(this); this.closeMode = null;
    }
    get width() { return px(this.w); }
    get height() { return px(this.h); }
    get artLayers() {
        const self = this;
        const arr = this.layers.filter((l) => l.typename === 'ArtLayer');
        arr.add = function () {
            const l = new Layer('圖層', 'NORMAL');
            insert(self, l, Math.max(self.layers.indexOf(self.activeLayer), 0));
            self.activeLayer = l;
            return l;
        };
        return arr;
    }
    save() {
        if (this.parentLayer) {
            // 智慧型物件內容存回：只更新主文件記憶體裡的內嵌內容，不寫入 PSD 檔
            this.parentLayer.store = snapshot(this);
        } else {
            psdOnDisk.saves++;
            psdOnDisk.soGuideVisible = this.layers.filter((l) => l.kind === 'SMARTOBJECT')
                .some((l) => l.store.layers.some((e) => isGuide(e) && e.visible));
        }
    }
    close(mode) { this.closeMode = mode; }
    saveAs(file) {
        let composite;
        if (this.parentLayer) {
            composite = { guideVisible: this.layers.some((l) => isGuide(l) && l.visible) };
        } else {
            composite = {
                outerGuideVisible: this.layers.some((l) => l.kind !== 'SMARTOBJECT' && isGuide(l) && l.visible),
                soGuideVisible: this.layers.filter((l) => l.kind === 'SMARTOBJECT' && l.visible)
                    .some((l) => l.store.layers.some((e) => isGuide(e) && e.visible)),
            };
        }
        outputs[file.path] = composite;
    }
    convertProfile() {}
    resizeImage(w, h) { this.w = w.as('px'); this.h = h.as('px'); }
    resizeCanvas(w, h, anchor) { this.w = w.as('px'); this.h = h.as('px'); canvasResizes.push(anchor); }
    get colorSamplers() {
        return { add(point) { samplerPoints.push(point); return { color: { rgb: { red: 253, green: 252, blue: 245 } }, remove() {} }; } };
    }
}

function insert(doc, layer, index) { layer.owner = doc; doc.layers.splice(index, 0, layer); }

function snapshot(doc) {
    return {
        w: doc.w, h: doc.h,
        layers: doc.layers.map((l) => ({ name: l.name, visible: l.visible, kind: l.kind, opacity: l.opacity, fillInfo: l.fillInfo })),
    };
}

function makeSmartObject(contentsW, contentsH, withGuide) {
    const so = new Layer('RAW', 'SMARTOBJECT');
    const layers = [{ name: '影像', visible: true, kind: 'NORMAL', opacity: 100, fillInfo: null }];
    if (withGuide) layers.unshift({ name: GUIDE_NAME, visible: true, kind: 'NORMAL', opacity: 45, fillInfo: null });
    so.store = { w: contentsW, h: contentsH, layers };
    return so;
}

// 每次「編輯內容」都是從內嵌資料開一份新文件；沒存回的修改（例如輸出 FB 時的隱藏）不會留下來
function openContents(so) {
    const d = new Doc('內容', so.store.w, so.store.h);
    d.parentLayer = so;
    so.store.layers.forEach((e, i) => {
        const l = new Layer(e.name, e.kind);
        l.visible = e.visible; l.opacity = e.opacity; l.fillInfo = e.fillInfo;
        insert(d, l, i);
    });
    d.activeLayer = d.layers[0];
    return d;
}

function makeMainDoc() {
    // 「建立 PSD」情境的底版是舊的 4:5 畫布（4160×5200），程式要自動調成 3:4；其餘情境的 PSD 已是 3:4
    const main = new Doc('main', 4160, scenario === 'create' ? 5200 : 5547);
    const bg = new Layer('背景'); insert(main, bg, 0); main.activeLayer = bg;
    return main;
}

let mainDoc = makeMainDoc();
if (scenario === 'existing') {
    // 已建立好的 PSD：智慧型物件在 (80,100)，內容裡已有參考圖層；外層另有舊版放在外面的參考圖層
    const so = makeSmartObject(4000, 5333, true);
    so.x = 80; so.y = 100; insert(mainDoc, so, 0);
    insert(mainDoc, new Layer(GUIDE_NAME), 0);
    psdOnDisk.soGuideVisible = true;
} else if (scenario !== 'create' && scenario !== 'noso') {
    throw new Error('未知情境：' + scenario);
}

app = {
    preferences: { rulerUnits: 'px' },
    backgroundColor: { rgb: { red: 255, green: 255, blue: 255 } },
    activeDocument: null,
    open() { this.activeDocument = mainDoc; return mainDoc; },
};

function executeAction(id) {
    const doc = app.activeDocument;
    if (id === 'Plc ') {
        const so = makeSmartObject(6000, 8000, false);
        so.x = (doc.w - 6000) / 2; so.y = (doc.h - 7500) / 2;
        insert(doc, so, Math.max(doc.layers.indexOf(doc.activeLayer), 0));
        doc.activeLayer = so;
    } else if (id === 'placedLayerEditContents') {
        assert.strictEqual(doc.activeLayer.kind, 'SMARTOBJECT', '編輯內容時作用中的圖層不是智慧型物件');
        app.activeDocument = openContents(doc.activeLayer);
    } else if (id === 'Mk  ') {
        const adj = new Layer('曝光度', 'ADJUSTMENT');
        insert(doc, adj, 0); doc.activeLayer = adj;
    }
}
class ActionDescriptor { putPath() {} putEnumerated() {} putDouble() {} putReference() {} putObject() {} }
class ActionReference { putClass() {} }
class FileStub { constructor(p) { this.path = p; this.exists = false; } remove() {} }
class SolidColor { constructor() { this.rgb = { red: 0, green: 0, blue: 0 }; } }

const context = {
    app, File: FileStub, SolidColor, ActionDescriptor, ActionReference, executeAction,
    JPEGSaveOptions: class {}, FormatOptions: { STANDARDBASELINE: 1 }, Extension: { LOWERCASE: 1 },
    Units: { PIXELS: 'px' }, LayerKind: { SMARTOBJECT: 'SMARTOBJECT' }, SaveOptions: { DONOTSAVECHANGES: 'DONOTSAVECHANGES' },
    ElementPlacement: { PLACEBEFORE: 'PLACEBEFORE', PLACEATBEGINNING: 'PLACEATBEGINNING', PLACEATEND: 'PLACEATEND' },
    SelectionType: { REPLACE: 1 }, ColorBlendMode: { NORMAL: 1 }, Intent: { RELATIVECOLORIMETRIC: 1 },
    DialogModes: { NO: 1 }, ResampleMethod: { BICUBIC: 1 }, AnchorPosition: { MIDDLECENTER: 'MIDDLECENTER' },
    UnitValue: (v) => px(v), stringIDToTypeID: (s) => s, charIDToTypeID: (s) => s, Math,
};

let thrown = null;
try { vm.runInNewContext(code, context); } catch (e) { thrown = e; }

const fb = outputs['/tmp/fb.jpg'];
const ig = outputs['/tmp/ig.jpg'];
const so = mainDoc.layers.find((l) => l.kind === 'SMARTOBJECT');

if (scenario === 'create') {
    assert.ifError(thrown);
    assert.ok(so, '建立 PSD 後沒有智慧型物件');
    // 圖層順序：參考圖層在智慧型物件內容的最上層（高於 RAW 影像與曝光度調整）
    const top = so.store.layers[0];
    assert.strictEqual(top.name, GUIDE_NAME, '參考圖層不在智慧型物件內容的最上層：' + so.store.layers.map((l) => l.name));
    assert.ok(so.store.layers.some((l) => l.name === '曝光度'), '曝光度調整圖層不見了');
    assert.strictEqual(mainDoc.layers.filter(isGuide).length, 0, '外層（智慧型物件外）不應該有參考圖層');
    // 畫布由 4:5（4160×5200）自動調成 3:4（4160×5547），上下對稱擴張，並用左上角像素顏色當背景色
    assert.strictEqual(mainDoc.h, 5547, '畫布高度沒有調成 3:4：' + mainDoc.h);
    assert.strictEqual(mainDoc.w, 4160, '畫布寬度不應改變：' + mainDoc.w);
    assert.deepStrictEqual(canvasResizes, ['MIDDLECENTER'], '應只以置中錨點調整畫布一次');
    assert.strictEqual(JSON.stringify(samplerPoints), '[[1,1]]', '應取底版左上角像素顏色');
    // 擴張後要在最底層補一層整張畫布的底色（底版沒有鎖定的背景圖層時，新擴張的區域是透明的）
    const fillLayer = mainDoc.layers[mainDoc.layers.length - 1];
    assert.strictEqual(fillLayer.name, '3:4 畫布底色', '最底層不是畫布底色圖層：' + mainDoc.layers.map((l) => l.name));
    assert.strictEqual(JSON.stringify(fillLayer.fillInfo.points), '[[0,0],[4160,0],[4160,5547],[0,5547]]', '底色沒有鋪滿整張畫布');
    assert.strictEqual(JSON.stringify(fillLayer.fillInfo.color.rgb), '{"red":253,"green":252,"blue":245}', '底色不是底版左上角像素的顏色');
    // 智慧型物件已置中：4000×5333 在 4160×5547（3:4） 畫布上
    // 3:4 的 4000px 寬對應高 5333.33px（不是整數），所以高度與垂直位置用誤差範圍比對
    const soHeight = 4000 * 4 / 3;
    assert.ok(so.x === 80 && so.store.w === 4000 && Math.abs(so.store.h - soHeight) < 0.5
        && Math.abs(so.y - (5547 - soHeight) / 2) < 0.5, `智慧型物件未置中或尺寸不對：${[so.x, so.y, so.store.w, so.store.h]}`);
    // 圓形位置：換算回整張畫布座標，應落在圓心 (4160-287, 5547-287)、半徑 135
    const pts = top.fillInfo.points;
    const cx = pts.reduce((s, p) => s + p[0], 0) / pts.length + so.x;
    const cy = pts.reduce((s, p) => s + p[1], 0) / pts.length + so.y;
    const r = Math.hypot(pts[0][0] + so.x - cx, pts[0][1] + so.y - cy);
    assert.ok(Math.abs(cx - 3873) < 1 && Math.abs(cy - 5260) < 1, `圓心位置不對：(${cx}, ${cy})`);
    assert.ok(Math.abs(r - 135) < 0.5, `半徑不對：${r}`);
    // 圓形必須完全落在智慧型物件內容範圍內（否則會被裁掉）
    for (const p of pts) assert.ok(p[0] >= 0 && p[0] <= 4000 && p[1] >= 0 && p[1] <= 5334, '圓形超出智慧型物件範圍');
    // PSD 存檔一次，存檔時參考圖層是顯示的；之後 FB、IG 輸出不影響 PSD
    assert.strictEqual(psdOnDisk.saves, 1, 'PSD 應只存檔一次');
    assert.strictEqual(psdOnDisk.soGuideVisible, true, 'PSD 內的參考圖層應維持顯示');
    assert.strictEqual(mainDoc.closeMode, 'DONOTSAVECHANGES', '輸出後必須不存回 PSD 就關閉');
}

if (scenario === 'existing') {
    assert.ifError(thrown);
    assert.strictEqual(psdOnDisk.saves, 0, '根據現有 PSD 輸出時不應存回 PSD');
    assert.strictEqual(canvasResizes.length, 0, '根據現有 PSD 輸出時不應調整畫布');
    assert.strictEqual(psdOnDisk.soGuideVisible, true, 'PSD 內的參考圖層應維持顯示');
    assert.strictEqual(mainDoc.closeMode, 'DONOTSAVECHANGES');
    assert.strictEqual(ig.outerGuideVisible, false, 'IG 不應看到外層舊版參考圖層');
}

if (scenario === 'noso') {
    assert.ifError(thrown);
    assert.strictEqual(psdOnDisk.saves, 0);
    assert.ok(ig, '沒有智慧型物件時仍應輸出 IG');
}

if (scenario === 'create' || scenario === 'existing') {
    assert.ok(fb, '沒有輸出 FB');
    assert.strictEqual(fb.guideVisible, false, 'FB 看到了參考圓形');
    assert.ok(ig, '沒有輸出 IG');
    assert.strictEqual(ig.soGuideVisible, false, 'IG 看到了智慧型物件內的參考圓形');
    assert.strictEqual(ig.outerGuideVisible, false, 'IG 看到了外層參考圖層');
}
if (scenario === 'noso') assert.strictEqual(ig.outerGuideVisible, false);

console.log('ok ' + scenario);
