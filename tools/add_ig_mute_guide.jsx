#target photoshop
// 把「IG 靜音圖示」位置參考（半透明天藍色圓形）補到「目前開啟的 PSD」的智慧型物件內容裡。
// 用途：afterraw.sh 之後新建的 PSD 會自動帶著這個圖層；這個指令碼只用來補救「已經建立好的舊 PSD」。
// 圖層放在智慧型物件「內」（上字是在智慧型物件裡做的），名稱以「[不輸出]」開頭：
// afterraw.sh 輸出 IG、FB 前會自動隱藏，所以只在 Photoshop 內看得到，不會進入成品。
// 用法：Photoshop 開啟要補的 PSD → 執行此指令碼 → 確認位置後存檔（Cmd+S）。
// 重複執行會先刪除舊的同名圖層再重建，所以也可用來更新位置。
// 舊版放在智慧型物件外的同名圖層一律刪除，與這個 PSD 有沒有智慧型物件無關（例如 IG 底版沒有智慧型物件，只會刪除、不會加入）。
//
// 量測依據：IG 手機畫面截圖（整張畫布含奶油色邊框佔滿畫面寬度）。畫布寬 4160px 時（4:5 與 3:4 的截圖量出的右、下距離相同；3:4 為 4160×5547），
// 靜音圓形直徑約 270px，圓心距畫布右緣、下緣各約 287px（誤差約 ±5px）。
// 畫布尺寸不同時，依寬度等比例縮放。下面四個數值須與 afterraw.sh 的 igMute* 一致。
(function () {
    if (app.documents.length == 0) {
        alert('請先開啟要補圖層的 PSD，再執行這個指令碼。');
        return;
    }

    var PREFIX = '[不輸出]';
    var LAYER_NAME = PREFIX + ' IG靜音圖示';
    var BASE_WIDTH = 4160;
    var DIAMETER = 270;       // 圓形直徑
    var RIGHT_MARGIN = 287;   // 圓心距畫布右緣
    var BOTTOM_MARGIN = 287;  // 圓心距畫布下緣
    var OPACITY = 45;         // 圖層不透明度（%）
    // 圓形顏色（RGB，0–255）；想換色改這三個數字，再重新執行即可（也要同步改 afterraw.sh 的 guideColor）
    var COLOR_RED = 86;
    var COLOR_GREEN = 156;
    var COLOR_BLUE = 214;

    var doc = app.activeDocument;

    // 一律先刪除舊版放在智慧型物件外的同名圖層（不論這個 PSD 有沒有智慧型物件，例如 IG 底版）
    var removedCount = 0;
    for (var i = doc.artLayers.length - 1; i >= 0; i--) {
        if (doc.artLayers[i].name == LAYER_NAME) {
            doc.artLayers[i].remove();
            removedCount++;
        }
    }

    // 找最上層第一個智慧型物件圖層（放入的 RAW）
    var soLayer = null;
    for (var k = 0; k < doc.layers.length; k++) {
        if (doc.layers[k].typename == 'ArtLayer' && doc.layers[k].kind == LayerKind.SMARTOBJECT) {
            soLayer = doc.layers[k];
            break;
        }
    }
    if (soLayer == null) {
        // 沒有智慧型物件就不加入新的參考圖層（新建 PSD 時會自動加入），但上面的清除照常完成
        alert((removedCount > 0 ? '已刪除智慧型物件外的舊圖層「' + LAYER_NAME + '」，請存檔。\n' : '這個 PSD 沒有需要刪除的舊圖層。\n')
            + '這個 PSD 沒有智慧型物件，所以沒有加入新的參考圖層。');
        return;
    }

    var oldRulerUnits = app.preferences.rulerUnits;
    app.preferences.rulerUnits = Units.PIXELS;

    try {
        // 先在整張畫布的座標算出圓形，再換算成智慧型物件內容的座標（智慧型物件在畫布上的範圍 = soLayer.bounds）
        var scale = doc.width.as('px') / BASE_WIDTH;
        var centerX = doc.width.as('px') - RIGHT_MARGIN * scale;
        var centerY = doc.height.as('px') - BOTTOM_MARGIN * scale;
        var radius = DIAMETER * scale / 2;
        var soBounds = soLayer.bounds;
        var layerLeft = soBounds[0].as('px');
        var layerTop = soBounds[1].as('px');
        var layerWidth = soBounds[2].as('px') - layerLeft;
        var layerHeight = soBounds[3].as('px') - layerTop;

        doc.activeLayer = soLayer;
        executeAction(stringIDToTypeID('placedLayerEditContents'), undefined, DialogModes.NO);
        var soDoc = app.activeDocument;
        var kx = soDoc.width.as('px') / layerWidth;
        var ky = soDoc.height.as('px') / layerHeight;

        // 刪除智慧型物件內舊的同名圖層
        for (var j = soDoc.artLayers.length - 1; j >= 0; j--) {
            if (soDoc.artLayers[j].name == LAYER_NAME) {
                soDoc.artLayers[j].remove();
            }
        }

        // 以 180 邊形近似圓形做選取範圍
        var points = [];
        for (var step = 0; step < 180; step++) {
            var angle = step * 2 * Math.PI / 180;
            points.push([(centerX + radius * Math.cos(angle) - layerLeft) * kx, (centerY + radius * Math.sin(angle) - layerTop) * ky]);
        }

        var guideLayer = soDoc.artLayers.add();
        guideLayer.name = LAYER_NAME;
        soDoc.activeLayer = guideLayer;

        var guideColor = new SolidColor();
        guideColor.rgb.red = COLOR_RED;
        guideColor.rgb.green = COLOR_GREEN;
        guideColor.rgb.blue = COLOR_BLUE;

        soDoc.selection.select(points, SelectionType.REPLACE, 0, true);
        soDoc.selection.fill(guideColor, ColorBlendMode.NORMAL, 100, false);
        soDoc.selection.deselect();

        guideLayer.opacity = OPACITY;
        guideLayer.move(soDoc, ElementPlacement.PLACEATBEGINNING);

        // 存回智慧型物件並關閉；PSD 本身要由你確認後自己存檔（Cmd+S）
        soDoc.save();
        soDoc.close(SaveOptions.DONOTSAVECHANGES);
        app.activeDocument = doc;
    } finally {
        app.preferences.rulerUnits = oldRulerUnits;
    }
})();
