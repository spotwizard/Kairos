#target photoshop
// 在目前開啟的「__IG 底版.psd」加入「IG 靜音圖示」位置參考圖層（半透明天藍色圓形，顏色可在下方 COLOR_RED／GREEN／BLUE 調整）。
// 圖層名稱以「[不輸出]」開頭：afterraw.sh 輸出 IG JPG 前會自動隱藏，所以只在 Photoshop 內看得到，不會進入成品。
// 用法：Photoshop 開啟 __IG 底版.psd → 檔案 → 指令碼 → 瀏覽… → 選此檔 → 確認位置後存檔（Cmd+S）。
// 重複執行會先刪除舊的同名圖層再重建，所以也可用來更新位置。
//
// 量測依據：IG 手機畫面截圖（整張畫布含奶油色邊框佔滿畫面寬度）。畫布寬 4160px、4:5（4160×5200）時，
// 靜音圓形直徑約 270px，圓心距畫布右緣、下緣各約 287px（誤差約 ±5px）。
// 畫布尺寸不同時，依寬度等比例縮放。
(function () {
    if (app.documents.length == 0) {
        alert('請先開啟 __IG 底版.psd，再執行這個指令碼。');
        return;
    }

    var LAYER_NAME = '[不輸出] IG靜音圖示';
    var BASE_WIDTH = 4160;
    var DIAMETER = 270;       // 圓形直徑
    var RIGHT_MARGIN = 287;   // 圓心距畫布右緣
    var BOTTOM_MARGIN = 287;  // 圓心距畫布下緣
    var OPACITY = 45;         // 圖層不透明度（%）
    // 圓形顏色（RGB，0–255）；想換色改這三個數字，再重新執行即可
    var COLOR_RED = 86;
    var COLOR_GREEN = 156;
    var COLOR_BLUE = 214;

    var doc = app.activeDocument;
    var oldRulerUnits = app.preferences.rulerUnits;
    app.preferences.rulerUnits = Units.PIXELS;

    try {
        var docWidth = doc.width.as('px');
        var docHeight = doc.height.as('px');
        var scale = docWidth / BASE_WIDTH;

        // 刪除舊的同名圖層（只找最上層）
        for (var i = doc.artLayers.length - 1; i >= 0; i--) {
            if (doc.artLayers[i].name == LAYER_NAME) {
                doc.artLayers[i].remove();
            }
        }

        var centerX = docWidth - RIGHT_MARGIN * scale;
        var centerY = docHeight - BOTTOM_MARGIN * scale;
        var radius = DIAMETER * scale / 2;

        // 以 180 邊形近似圓形做選取範圍
        var points = [];
        for (var step = 0; step < 180; step++) {
            var angle = step * 2 * Math.PI / 180;
            points.push([centerX + radius * Math.cos(angle), centerY + radius * Math.sin(angle)]);
        }

        var guideLayer = doc.artLayers.add();
        guideLayer.name = LAYER_NAME;
        doc.activeLayer = guideLayer;

        var guideColor = new SolidColor();
        guideColor.rgb.red = COLOR_RED;
        guideColor.rgb.green = COLOR_GREEN;
        guideColor.rgb.blue = COLOR_BLUE;

        doc.selection.select(points, SelectionType.REPLACE, 0, true);
        doc.selection.fill(guideColor, ColorBlendMode.NORMAL, 100, false);
        doc.selection.deselect();

        guideLayer.opacity = OPACITY;
        guideLayer.move(doc, ElementPlacement.PLACEATBEGINNING);
    } finally {
        app.preferences.rulerUnits = oldRulerUnits;
    }
})();
