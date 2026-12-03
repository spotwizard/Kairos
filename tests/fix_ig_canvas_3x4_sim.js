// 以 Node 模擬 Photoshop 的 DOM，實際執行 tools/fix_ig_canvas_3x4.jsx，
// 驗證修正 4:5 底版、補救透明邊 3:4 舊 PSD、鎖定背景圖層、重複執行略過與批次處理等情境。
// 這只是對邏輯與順序的模擬，不能取代 Photoshop 實機驗證。
'use strict';
const vm = require('vm');
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const jsxPath = path.resolve(__dirname, '../tools/fix_ig_canvas_3x4.jsx');
const rawCode = fs.readFileSync(jsxPath, 'utf8');
// 去掉第一行 ExtendScript 專用指令 `#target photoshop`
const code = rawCode.replace(/^#target[^\n]*\n/, '');

function px(v) { return { value: v, as() { return v; } }; }

class Layer {
    constructor(name, opts) {
        opts = opts || {};
        this.name = name;
        this.typename = 'ArtLayer';
        this.kind = opts.kind || 'NORMAL';
        this.isBackgroundLayer = !!opts.isBackgroundLayer;
        this.visible = opts.visible !== undefined ? opts.visible : true;
        this.opacity = opts.opacity !== undefined ? opts.opacity : 100;
        this.allLocked = !!opts.allLocked;
        this.pixelsLocked = !!opts.pixelsLocked;
        this.positionLocked = !!opts.positionLocked;
        this.transparentPixelsLocked = !!opts.transparentPixelsLocked;
        this.rect = opts.rect || null; // [left, top, right, bottom]
        this.owner = null;
        this.fillInfo = null;
    }
    get bounds() {
        const r = this.rect || [0, 0, this.owner.w, this.owner.h];
        return r.map(px);
    }
    remove() {
        const i = this.owner.layers.indexOf(this);
        if (i >= 0) this.owner.layers.splice(i, 1);
    }
    move(target, placement) {
        if (target === this) return;
        const doc = this.owner;
        if (target instanceof Doc && placement === 'PLACEATEND') {
            const last = doc.layers[doc.layers.length - 1];
            if (last && last.isBackgroundLayer) throw new Error('不可移到背景圖層下方');
            this.remove();
            doc.layers.push(this);
            return;
        }
        throw new Error('模擬器不支援的 move：' + placement);
    }
    merge() {
        const doc = this.owner;
        const idx = doc.layers.indexOf(this);
        assert.ok(idx >= 0 && idx + 1 < doc.layers.length, 'merge() 下方沒有可合併的圖層');
        const below = doc.layers[idx + 1];
        this.remove();
        // 合併後範圍涵蓋兩層的聯集
        const r1 = this.rect || [0, 0, doc.w, doc.h];
        const r2 = below.rect || [0, 0, doc.w, doc.h];
        below.rect = [Math.min(r1[0], r2[0]), Math.min(r1[1], r2[1]), Math.max(r1[2], r2[2]), Math.max(r1[3], r2[3])];
        doc.activeLayer = below;
        return below;
    }
}

class Selection {
    constructor(doc) { this.doc = doc; this.points = null; }
    select(points) { this.points = points; }
    fill(color) {
        const l = this.doc.activeLayer;
        l.fillInfo = { points: this.points, color: { rgb: { ...color.rgb } } };
        const xs = this.points.map((p) => p[0]);
        const ys = this.points.map((p) => p[1]);
        l.rect = [Math.min(...xs), Math.min(...ys), Math.max(...xs), Math.max(...ys)];
    }
    deselect() { this.points = null; }
}

class Doc {
    constructor(name, w, h, samplerFn) {
        this.name = name;
        this.w = w;
        this.h = h;
        this.layers = [];
        this.activeLayer = null;
        this.selection = new Selection(this);
        this.resizes = [];
        this.samplerLog = [];
        this.activeSamplers = 0;
        this.samplerFn = samplerFn;
    }
    get width() { return px(this.w); }
    get height() { return px(this.h); }
    addLayer(layer) {
        layer.owner = this;
        this.layers.push(layer);
        if (!this.activeLayer) this.activeLayer = layer;
        return layer;
    }
    get artLayers() {
        const self = this;
        const arr = this.layers.filter((l) => l.typename === 'ArtLayer');
        arr.add = function () {
            const l = new Layer('圖層', { rect: [0, 0, 0, 0] });
            l.owner = self;
            self.layers.unshift(l);
            self.activeLayer = l;
            return l;
        };
        return arr;
    }
    resizeCanvas(w, h, anchor) {
        const oldH = this.h;
        const newW = w.as('px');
        const newH = h.as('px');
        const dy = Math.round((newH - oldH) / 2);
        this.w = newW;
        this.h = newH;
        this.resizes.push({ w: newW, h: newH, anchor, bgColor: { ...currentApp.backgroundColor.rgb } });
        for (const l of this.layers) {
            if (l.isBackgroundLayer) {
                l.rect = [0, 0, newW, newH];
            } else if (l.rect) {
                l.rect = [l.rect[0], l.rect[1] + dy, l.rect[2], l.rect[3] + dy];
            }
        }
    }
    get colorSamplers() {
        const self = this;
        return {
            add(point) {
                self.samplerLog.push(point);
                self.activeSamplers++;
                return {
                    get color() {
                        const rgb = self.samplerFn(point, self);
                        if (!rgb) throw new Error('透明像素無法取樣');
                        return { rgb };
                    },
                    remove() { self.activeSamplers--; },
                };
            },
        };
    }
}

class SolidColor { constructor() { this.rgb = { red: 0, green: 0, blue: 0 }; } }

let currentApp = null;

function runScript(docs, activeIndex, confirmResult) {
    const alerts = [];
    const confirms = [];
    const initialBg = { rgb: { red: 255, green: 255, blue: 255 } };
    const app = {
        preferences: { rulerUnits: 'cm' },
        backgroundColor: initialBg,
        documents: docs,
        activeDocument: docs[activeIndex] || null,
    };
    currentApp = app;

    const context = {
        app,
        SolidColor,
        Units: { PIXELS: 'px' },
        LayerKind: { NORMAL: 'NORMAL', SMARTOBJECT: 'SMARTOBJECT' },
        ElementPlacement: { PLACEATEND: 'PLACEATEND' },
        SelectionType: { REPLACE: 1 },
        ColorBlendMode: { NORMAL: 1 },
        AnchorPosition: { MIDDLECENTER: 'MIDDLECENTER' },
        UnitValue: (v) => px(v),
        Math,
        alert: (msg) => alerts.push(msg),
        confirm: (msg) => { confirms.push(msg); return confirmResult; },
    };

    vm.runInNewContext(code, context);
    assert.strictEqual(app.preferences.rulerUnits, 'cm', '執行後未還原 rulerUnits');
    assert.strictEqual(app.backgroundColor, initialBg, '執行後未還原 backgroundColor');
    for (const d of docs) {
        assert.strictEqual(d.activeSamplers, 0, `${d.name} 殘留未移除的 colorSampler`);
    }
    return { app, alerts, confirms };
}

const CREAM = { red: 251, green: 251, blue: 244 };

// 1. 修正 4:5 單層未鎖定「__IG 底版.psd」→ 變成單層 3:4 滿版「背景」；再跑一次會略過
{
    const doc = new Doc('__IG 底版.psd', 4100, 5125, ([x, y]) => (x >= 1 && y >= 0 && y < 5125 ? CREAM : null));
    doc.addLayer(new Layer('背景', { rect: [0, 0, 4100, 5125] }));

    const r1 = runScript([doc], 0, true);
    assert.strictEqual(doc.w, 4100);
    assert.strictEqual(doc.h, 5467);
    assert.strictEqual(doc.resizes.length, 1);
    assert.strictEqual(doc.resizes[0].anchor, 'MIDDLECENTER');
    assert.strictEqual(doc.layers.length, 1, '單層底版修正後應維持單一圖層：' + doc.layers.map((l) => l.name));
    assert.strictEqual(doc.layers[0].name, '背景');
    assert.deepStrictEqual(doc.layers[0].rect, [0, 0, 4100, 5467]);
    assert.deepStrictEqual(doc.layers[0].fillInfo.color.rgb, CREAM);
    assert.match(r1.alerts[0], /已修正 1 張/);

    // 重複執行應略過
    const r2 = runScript([doc], 0, true);
    assert.strictEqual(doc.resizes.length, 1);
    assert.strictEqual(doc.layers.length, 1);
    assert.match(r2.alerts[0], /略過 1 張/);
}

// 2. 補救已建立的透明邊 3:4 舊 PSD（如北川咖啡：畫布 4100×5467，背景僅 0,171..4100,5296，上下透明）
{
    const doc = new Doc('20261127_DSC02134.psd', 4100, 5467, ([x, y]) => (y >= 171 && y < 5296 ? CREAM : null));
    doc.addLayer(new Layer('20261127_DSC02134', { kind: 'SMARTOBJECT', rect: [50, 59, 4050, 5408] }));
    doc.addLayer(new Layer('背景', { rect: [0, 171, 4100, 5296] }));

    const r1 = runScript([doc], 0, true);
    assert.strictEqual(doc.resizes.length, 0, '已是 3:4 不應再 resizeCanvas');
    assert.deepStrictEqual(doc.layers.map((l) => l.name), ['20261127_DSC02134', '背景', '3:4 畫布底色']);
    assert.deepStrictEqual(doc.layers[2].rect, [0, 0, 4100, 5467]);
    assert.deepStrictEqual(doc.layers[2].fillInfo.color.rgb, CREAM);
    assert.match(r1.alerts[0], /已修正 1 張/);

    // 重複執行應略過
    const r2 = runScript([doc], 0, true);
    assert.deepStrictEqual(doc.layers.map((l) => l.name), ['20261127_DSC02134', '背景', '3:4 畫布底色']);
    assert.match(r2.alerts[0], /略過 1 張/);
}

// 3. 補救更舊的 4:5 多層 PSD（擴張為 3:4 並在最底層補色，不動原圖層）
{
    const doc = new Doc('old_4x5.psd', 4100, 5125, () => CREAM);
    doc.addLayer(new Layer('RAW', { kind: 'SMARTOBJECT', rect: [50, 62, 4050, 5062] }));
    doc.addLayer(new Layer('背景', { rect: [0, 0, 4100, 5125] }));

    runScript([doc], 0, true);
    assert.strictEqual(doc.h, 5467);
    assert.strictEqual(doc.resizes.length, 1);
    assert.deepStrictEqual(doc.layers.map((l) => l.name), ['RAW', '背景', '3:4 畫布底色']);
    assert.deepStrictEqual(doc.layers[2].rect, [0, 0, 4100, 5467]);
}

// 4. 鎖定背景圖層（isBackgroundLayer=true）：resizeCanvas 前先設 backgroundColor，不另建底色圖層
{
    const doc = new Doc('locked_bg.psd', 4100, 5125, () => CREAM);
    doc.addLayer(new Layer('背景', { isBackgroundLayer: true, rect: [0, 0, 4100, 5125] }));

    runScript([doc], 0, true);
    assert.strictEqual(doc.h, 5467);
    assert.deepStrictEqual(doc.resizes[0].bgColor, CREAM);
    assert.strictEqual(doc.layers.length, 1);
    assert.deepStrictEqual(doc.layers[0].rect, [0, 0, 4100, 5467]);
}

// 5. 取樣左緣透明時自動改取右緣，不殘留 colorSampler
{
    const doc = new Doc('fallback.psd', 4100, 5467, ([x, y]) => (x > 2000 && y >= 171 && y < 5296 ? CREAM : null));
    doc.addLayer(new Layer('RAW', { kind: 'SMARTOBJECT', rect: [50, 59, 4050, 5408] }));
    doc.addLayer(new Layer('背景', { rect: [0, 171, 4100, 5296] }));

    runScript([doc], 0, true);
    assert.strictEqual(doc.samplerLog.length, 2);
    assert.deepStrictEqual(doc.layers[2].fillInfo.color.rgb, CREAM);
}

// 6. 多檔開啟：選「是」一次處理全部，並還原 activeDocument；選「否」只處理目前這張
{
    const broken1 = new Doc('a.psd', 4100, 5467, ([, y]) => (y >= 171 && y < 5296 ? CREAM : null));
    broken1.addLayer(new Layer('RAW', { kind: 'SMARTOBJECT', rect: [50, 59, 4050, 5408] }));
    broken1.addLayer(new Layer('背景', { rect: [0, 171, 4100, 5296] }));

    const okDoc = new Doc('b.psd', 4100, 5467, () => CREAM);
    okDoc.addLayer(new Layer('RAW', { kind: 'SMARTOBJECT', rect: [50, 59, 4050, 5408] }));
    okDoc.addLayer(new Layer('背景', { rect: [0, 0, 4100, 5467] }));

    const broken2 = new Doc('c.psd', 4100, 5467, ([, y]) => (y >= 171 && y < 5296 ? CREAM : null));
    broken2.addLayer(new Layer('RAW', { kind: 'SMARTOBJECT', rect: [50, 59, 4050, 5408] }));
    broken2.addLayer(new Layer('背景', { rect: [0, 171, 4100, 5296] }));

    // 先測選「否」：只修目前這張（index 0 = broken1），不動 broken2
    const rSingle = runScript([broken1, okDoc, broken2], 0, false);
    assert.strictEqual(rSingle.confirms.length, 1);
    assert.strictEqual(broken1.layers.length, 3);
    assert.strictEqual(broken2.layers.length, 2, '選「否」時不應處理其他文件');
    assert.strictEqual(rSingle.app.activeDocument, broken1);

    // 再測選「是」：broken1 與 okDoc 略過，broken2 被修正，activeDocument 維持原樣
    const rAll = runScript([broken1, okDoc, broken2], 1, true);
    assert.strictEqual(broken2.layers.length, 3);
    assert.strictEqual(rAll.app.activeDocument, okDoc);
    assert.match(rAll.alerts[0], /已修正 1 張，略過 2 張/);
}

console.log('ok fix_ig_canvas_3x4');
