#target photoshop
// 把目前開啟的 PSD（或全部已開啟的 PSD）修正為 3:4 滿版底色：
// 1. 修正「__IG 底版.psd」本身：畫布從 4:5 調成 3:4（寬度不變、上下對稱擴張），
//    把單一「背景」圖層補成整張 3:4 滿版底色，維持單一圖層。底版修好後，之後新建的 PSD 不必再補層。
// 2. 補救已建立但上下留有透明邊（棋盤格）的 3:4 舊 PSD（例如 73cf911 前建立的 PSD）：
//    在最底層補一層整張畫布的「3:4 畫布底色」，不動既有的智慧型物件與文字／調整圖層。
// 3. 若畫布已是 3:4 且最底層已鋪滿整張畫布，則略過不動（可安全重複執行）。
//
// 用法：
//   1. 用 Photoshop 開啟「__IG 底版.psd」或要補救的 PSD（可一次開多張，例如用 afterraw.sh 的「開啟 PSD 檔案」）
//   2. 執行此指令碼（終端機：open -b com.adobe.Photoshop tools/fix_ig_canvas_3x4.jsx）
//   3. 確認畫面沒有透明邊後存檔（Cmd+S）
(function () {
    if (app.documents.length == 0) {
        alert('請先開啟「__IG 底版.psd」或要補救的 PSD，再執行這個指令碼。');
        return;
    }

    var FILL_LAYER_NAME = '3:4 畫布底色';

    // 取底版邊框底色：優先取左緣垂直正中央，避開 1px 邊緣羽化，也避開舊 PSD 上下透明區域與中央 4000px 照片
    function sampleBorderColor(doc) {
        var fillColor = new SolidColor();
        fillColor.rgb.red = app.backgroundColor.rgb.red;
        fillColor.rgb.green = app.backgroundColor.rgb.green;
        fillColor.rgb.blue = app.backgroundColor.rgb.blue;

        var w = doc.width.as('px');
        var h = doc.height.as('px');
        var inset = Math.min(10, Math.max(2, Math.floor(w * 0.002)));
        var midY = Math.round(h / 2);
        var candidates = [
            [inset, midY],
            [Math.max(1, w - inset), midY],
            [2, 2]
        ];

        for (var i = 0; i < candidates.length; i++) {
            var sampler = null;
            try {
                sampler = doc.colorSamplers.add(candidates[i]);
                var rgb = sampler.color.rgb;
                fillColor.rgb.red = rgb.red;
                fillColor.rgb.green = rgb.green;
                fillColor.rgb.blue = rgb.blue;
                return fillColor;
            } catch (sampleError) {
                // 該點為透明像素或取樣失敗，改試下一個候選位置
            } finally {
                if (sampler != null) {
                    try { sampler.remove(); } catch (removeError) {}
                }
            }
        }
        return fillColor;
    }

    function layerCoversCanvas(layer, canvasW, canvasH) {
        if (layer == null || layer.typename != 'ArtLayer' || !layer.visible) {
            return false;
        }
        if (layer.isBackgroundLayer) {
            return true;
        }
        if (layer.opacity < 100) {
            return false;
        }
        var b = layer.bounds;
        return b[0].as('px') <= 0
            && b[1].as('px') <= 0
            && b[2].as('px') >= canvasW
            && b[3].as('px') >= canvasH;
    }

    function fixDocument(doc) {
        app.activeDocument = doc;

        var oldRulerUnits = app.preferences.rulerUnits;
        var oldBgColor = app.backgroundColor;
        app.preferences.rulerUnits = Units.PIXELS;

        try {
            var canvasW = doc.width.as('px');
            var canvasH = doc.height.as('px');
            var targetH = Math.round(canvasW * 4 / 3);
            var needsResize = Math.abs(canvasH - targetH) > 1;

            var bottomLayer = doc.layers.length > 0 ? doc.layers[doc.layers.length - 1] : null;
            if (!needsResize && layerCoversCanvas(bottomLayer, canvasW, canvasH)) {
                return 'skipped';
            }

            var fillColor = sampleBorderColor(doc);

            if (needsResize) {
                app.backgroundColor = fillColor;
                doc.resizeCanvas(doc.width, UnitValue(targetH, 'px'), AnchorPosition.MIDDLECENTER);
                canvasW = doc.width.as('px');
                canvasH = doc.height.as('px');
            }

            // 底版若有鎖定的背景圖層，resizeCanvas 已用底色填滿新增區域，不需要另建底色圖層
            bottomLayer = doc.layers.length > 0 ? doc.layers[doc.layers.length - 1] : null;
            if (bottomLayer != null && bottomLayer.typename == 'ArtLayer' && bottomLayer.isBackgroundLayer) {
                return needsResize ? 'fixed' : 'skipped';
            }

            // 清除既有同名底色圖層，避免重複補救時疊出多層
            for (var i = doc.artLayers.length - 1; i >= 0; i--) {
                if (doc.layers.length <= 1) {
                    break;
                }
                if (doc.artLayers[i].name == FILL_LAYER_NAME && !doc.artLayers[i].isBackgroundLayer) {
                    doc.artLayers[i].remove();
                }
            }

            // 單層一般圖層（例如 __IG 底版.psd 只有一層「背景」）：補完底色後往下合併成單一滿版圖層
            var singleLayer = doc.layers.length == 1 ? doc.layers[0] : null;
            var canMergeSingleTemplate = singleLayer != null
                && singleLayer.typename == 'ArtLayer'
                && singleLayer.kind == LayerKind.NORMAL
                && !singleLayer.isBackgroundLayer
                && singleLayer.visible
                && !singleLayer.allLocked
                && !singleLayer.pixelsLocked
                && !singleLayer.positionLocked
                && !singleLayer.transparentPixelsLocked;
            var singleLayerName = canMergeSingleTemplate ? singleLayer.name : null;

            var fillLayer = doc.artLayers.add();
            fillLayer.name = FILL_LAYER_NAME;
            doc.activeLayer = fillLayer;
            doc.selection.select(
                [[0, 0], [canvasW, 0], [canvasW, canvasH], [0, canvasH]],
                SelectionType.REPLACE,
                0,
                false
            );
            doc.selection.fill(fillColor, ColorBlendMode.NORMAL, 100, false);
            doc.selection.deselect();
            fillLayer.move(doc, ElementPlacement.PLACEATEND);

            if (canMergeSingleTemplate) {
                doc.activeLayer = singleLayer;
                var mergedLayer = singleLayer.merge();
                mergedLayer.name = singleLayerName;
            }

            return 'fixed';
        } finally {
            app.backgroundColor = oldBgColor;
            app.preferences.rulerUnits = oldRulerUnits;
        }
    }

    var originalDoc = app.activeDocument;
    var targets = [originalDoc];
    if (app.documents.length > 1) {
        var processAll = confirm(
            '目前開啟了 ' + app.documents.length + ' 個文件。\n'
            + '要一併修正全部已開啟的 PSD 嗎？\n'
            + '（選「否」只處理目前這張：' + originalDoc.name + '）'
        );
        if (processAll) {
            targets = [];
            for (var d = 0; d < app.documents.length; d++) {
                targets.push(app.documents[d]);
            }
        }
    }

    var fixedCount = 0;
    var skippedCount = 0;
    var failed = [];

    for (var t = 0; t < targets.length; t++) {
        try {
            var status = fixDocument(targets[t]);
            if (status == 'fixed') {
                fixedCount++;
            } else {
                skippedCount++;
            }
        } catch (err) {
            failed.push(targets[t].name + '：' + err.message);
        }
    }

    app.activeDocument = originalDoc;

    var summary = '處理完成：已修正 ' + fixedCount + ' 張';
    if (skippedCount > 0) {
        summary += '，略過 ' + skippedCount + ' 張（已是 3:4 滿版）';
    }
    if (failed.length > 0) {
        summary += '，失敗 ' + failed.length + ' 張：\n' + failed.join('\n');
    } else if (fixedCount > 0) {
        summary += '。\n請確認畫面沒有透明邊後存檔（Cmd+S）。';
    } else {
        summary += '，無需調整。';
    }
    alert(summary);
})();
