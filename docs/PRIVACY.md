# TeachLens 隱私權說明

更新日期：2026-12-30　·　適用版本：1.3.0-beta.10 起

**TeachLens 沒有帳號、廣告、使用追蹤或自己的伺服器。** 你的畫面、按鍵、錄影和檔案都留在這台 Mac，開發者看不到。唯一可能離開這台 Mac 的是語音：字幕語言不支援本機辨識時，macOS 會把聲音送到 Apple 辨識（見下方）。

## 各項權限的用途

| 權限 | 用在哪裡 | 資料怎麼處理 |
|---|---|---|
| 螢幕錄製 | 放大、截圖、辨識文字、長截圖、錄影、鏡像視窗 | 只在你使用這些功能時擷取。截圖放進剪貼簿或你選的位置，錄影存到你選的位置 |
| 輸入監控 | 在畫面上顯示按鍵與滑鼠點擊 | 只用來即時顯示，不寫入檔案。密碼欄位啟用安全輸入時，macOS 不會把按鍵交給 TeachLens |
| 麥克風 | 即時字幕、錄影收音、截圖語音備註 | 只在你開啟這些功能時使用 |
| 語音辨識 | 即時字幕、截圖語音備註 | 見「字幕與語音」 |
| 相機（選用） | 錄影時的子母畫面 | 只在你開啟時使用，畫面只進入你的錄影 |
| 輔助使用（選用） | 自動打字 | 只用來輸入你準備的文字，並在這段時間接收 Esc 等按鍵 |

不給某項權限，只有對應的功能不能用，其他功能照常。可隨時在「系統設定 ▸ 隱私權與安全性」關閉。

## 字幕與語音

- 語音辨識由 macOS 提供。語言支援本機辨識時，TeachLens 會要求**只在這台 Mac 上辨識**。
- 「中文＋English（混合）」只在這台 Mac 上辨識。第一次使用時，macOS 可能會向 Apple 下載語言模型；聲音不會送出。為了重聽每一句，那一句的聲音會暫時留在記憶體，不會存成檔案。
- 語言不支援本機辨識時，macOS 會把聲音送到 Apple 辨識，由 [Apple 的隱私權政策](https://www.apple.com/legal/privacy/) 規範。
- TeachLens 不會自動把字幕存成檔案。只有你選擇匯出，或在下課時選擇保存，才會存檔。

## 留在這台 Mac 的資料

- **設定**：偏好設定檔 `io.github.fw1201.teachlens`。
- **白板與未存檔的錄影**：`~/Library/Application Support/TeachLens/`。
- **最近的截圖與文字**：只在 TeachLens 執行時保留，結束後消失。你另外存下的常用文字會留在設定裡。

想全部移除時，刪除 App、上面的資料夾，並在終端機執行 `defaults delete io.github.fw1201.teachlens`。

## 分享畫面時

TeachLens 會盡量不讓老師專用的工具列與通知進入自己的錄影和鏡像。較新的 macOS 上，會議軟體分享「整個螢幕」時，學生仍可能看得到。

## 問題與更新

有問題請到 [GitHub Issues](https://github.com/FW1201/TeachLens/issues)。說明有變動時會更新本頁，修改紀錄公開在 GitHub。

---

**English summary.** TeachLens has no accounts, ads, analytics or servers of its own. Screen content, keystrokes, recordings and files stay on your Mac. Speech recognition is provided by macOS: it runs on the Mac when the language supports it; otherwise macOS sends the audio to Apple. Each permission is used only for the feature it belongs to, while that feature is on.
