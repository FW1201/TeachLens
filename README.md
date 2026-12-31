<p align="center"><img src="docs/icon.png" width="140" alt="TeachLens 圖示"></p>

<h1 align="center">TeachLens 使用說明</h1>

<p align="center">線上教學、錄製教學影片時，讓學生看清楚你按了什麼、指著哪裡、說了什麼。</p>

<p align="center">
  <a href="https://github.com/FW1201/TeachLens/releases/latest"><b>⬇︎ 下載最新版</b></a> ·
  <a href="#安裝">安裝</a> ·
  <a href="#第一次上課">第一次上課</a> ·
  <a href="#快捷鍵一覽">快捷鍵</a> ·
  <a href="#我想">功能教學</a> ·
  <a href="#常見問題">常見問題</a>
</p>

<p align="center">免費、開源 · 經 Apple 公證 · macOS 14 以上，Apple 晶片與 Intel 都能用<br>
Fork 開發：<a href="https://www.facebook.com/Journal.of.Digital.Narrative">數位敘事力期刊 Journal of Digital Narrative</a></p>

<p align="center"><img src="docs/screenshots/19-whiteboard.png" width="780" alt="TeachLens 多頁白板，上方是繪圖工具列，下方是頁碼"></p>

> **English:** TeachLens is a free, open-source macOS menu-bar app for online teaching: keystroke display with Windows equivalents, spotlight, zoom, on-screen drawing, whiteboard, live captions and screen recording. The app is available in English and Traditional Chinese; this guide is in Traditional Chinese. [Download](https://github.com/FW1201/TeachLens/releases/latest).

## 安裝

1. 到 **[下載頁](https://github.com/FW1201/TeachLens/releases/latest)** 下載 `TeachLens-版本.dmg`。
2. 打開 DMG，把 **TeachLens** 拖到 **Applications（應用程式）**。
3. 雙擊 TeachLens，系統詢問時按 **打開**。
4. 跟著新手引導走：選擇學生用 Mac 或 Windows → 開啟權限 → 試按 ⌘C。

TeachLens 沒有 Dock 圖示，打開後在**螢幕右上角的選單列**（金色放大鏡）。

### 需要的權限

到「系統設定 ▸ 隱私權與安全性」開啟。只需要開你會用到的：

| 權限 | 什麼功能需要 |
|---|---|
| 螢幕錄製 | 放大、截圖、錄影 |
| 輸入監控 | 顯示按鍵與滑鼠點擊 |
| 麥克風、語音辨識 | 即時字幕（錄影收音只需要麥克風） |
| 相機 | 老師頭像 |
| 輔助使用 | 自動打字（macOS 27 改名為「覆蓋系統與App防護」，要按「＋」加入 TeachLens） |

> [!IMPORTANT]
> 開啟「螢幕錄製」「輸入監控」或「輔助使用」後，要**結束並重新打開 TeachLens** 才會生效。

你的畫面、按鍵和錄影都留在這台 Mac。字幕語言不支援本機辨識時，macOS 會把聲音送到 Apple 辨識。詳見 [隱私權說明](docs/PRIVACY.md)。

### 更新與移除

- **更新**：下載新版 DMG，取代「應用程式」裡的 TeachLens，設定會保留。從 1.3.0 beta 或更早版本更新時，需要重新允許一次權限。
- **移除**：把 TeachLens 丟到垃圾桶。要連設定、白板一起清除，見 [隱私權說明](docs/PRIVACY.md#留在這台-mac-的資料)。

## 第一次上課

**上課前**

1. 選單列 ▸ **總覽與測試…**：確認權限都已允許，用「試試麥克風」看音量條會不會動。
2. 不熟的功能按 **立即測試** 看效果。

**上課時**

1. 在 Google Meet、Zoom 或 Teams 選擇分享 **整個螢幕**。只分享單一視窗時，學生看不到按鍵、聚光燈和字幕。
2. 選單列 ▸ **開始上課**。TeachLens 會檢查權限、套用課程模式，並打開右下角的圖形工具列。
3. 照常操作。你按的快捷鍵會顯示在畫面下方。
4. 需要強調時，從工具列選聚光燈、畫筆或白板。

**下課時**

選單列 ▸ **下課**，設定會還原成上課前的樣子。有逐字稿或白板內容時，會問你要不要一起存檔。

> [!TIP]
> 突然需要清空畫面？按 **⌃⌥⌘H** 立刻隱藏按鍵、字幕和聚光燈，再按一次恢復。

## 快捷鍵一覽

符號：⌃ Control　⌥ Option　⇧ Shift　⌘ Command。忘記時，按住 **⌃** 約 1 秒會出現提示小卡。

| 上課常用 | 快捷鍵 | 擷取與錄影 | 快捷鍵 |
|---|---|---|---|
| 顯示／隱藏按鍵 | ⌃0 | 截圖到剪貼簿 | ⌃6 |
| 聚光燈 | ⌃⇧0 | 截圖存檔 | ⌃⇧6 |
| 即時字幕 | ⌃⇧C | 擷取文字與 QR 碼 | ⌃⌥6 |
| 多頁白板 | ⌃⇧W | 長截圖到剪貼簿／存檔 | ⌃8／⌃⇧8 |
| 凍結畫面並放大 | ⌃1 | 錄全螢幕／區域 | ⌃5／⌃⇧5 |
| 在畫面上畫 | ⌃2 | 自動打字 | ⌃7 |
| 即時放大 | ⌃4 | 鏡像整個螢幕／區域／視窗 | ⌃9／⌃⇧9／⌃⌥9 |
| 課堂倒數 | ⌃⇧T | 休息計時器 | ⌃3 |

- 都能在 **設定** 裡修改：按下快捷鍵按鈕，再按新的組合。和其他功能重複時會告訴你是哪一個。
- 「即時標註」「暫停錄影」「開始上課」預設沒有快捷鍵，可以自己加。

## 我想……

### 讓學生看到我按的快捷鍵

按 **⌃0** 開關。預設只顯示快捷鍵，一般打字不會露出；輸入密碼時會自動暫停。

- **學生用 Windows**：設定 ▸ 按鍵與游標 ▸ 開啟 **Windows 對照**，⌘C 下方就會出現 Ctrl + C。也可以把「主要顯示」改成 Windows。
- **發對照表**：同一頁的 **匯出 Mac ↔ Windows 對照講義（PDF）…**，一頁 A4。
- **示範特定按鍵**：用「自訂快捷鍵」加上說明，例如 B 是「筆刷工具」。
- **被會議控制列擋住**：確認「避開會議軟體控制列」已開啟。
- **雙螢幕**：把「分享中的螢幕」設成學生看到的那一個。

Windows 對照是建議值，實際按鍵可能因軟體而異。

### 帶學生看重點

- **聚光燈（⌃⇧0）**：畫面變暗，只亮滑鼠周圍。逐行讀文字時，形狀可改成寬條。
- **游標光圈**：平時黃色，按住左鍵變藍、右鍵變紅，大小可調。
- **即時放大（⌃4）**：畫面持續更新，適合邊操作邊講。
- **凍結放大（⌃1）**：畫面停住，適合講解細節；滾輪調整倍率，按 Esc 離開。

### 在畫面上畫重點

按 **⌃2** 直接畫，左側會出現工具盤，可選畫筆、形狀、文字和顏色。按 **Esc** 離開。

| 操作 | 按鍵 |
|---|---|
| 直線／方框／箭頭／橢圓 | 按住 ⇧／⌃／⌃⇧／Tab 拖曳 |
| 紅／綠／藍／橘／黃／粉／白／黑 | R／G／B／O／Y／P／W／K；加 ⇧ 變螢光筆 |
| 打字 | T |
| 復原／全部清除 | ⌘Z／E |

影片播放中想圈重點，改用 **即時標註**（選單列 ▸ 工具）：畫面不會停，按 **D** 換成雷射筆，還能照常點按。

### 寫白板

按 **⌃⇧W** 打開。上方選工具、顏色和背景，下方換頁或新增頁面，內容會自動保存。

- 插入螢幕截圖再標註，或按 ⌘V 貼上圖片和文字。
- 點頁碼可看所有頁面的縮圖。
- 匯出全部頁面成 PDF，或把本頁存成 PNG。

分享單一視窗時學生看不到白板，請分享整個螢幕，或改成分享白板視窗。

### 顯示字幕、留下逐字稿

按 **⌃⇧C** 開關。語言、位置和匯出都在選單列 ▸ 工具 ▸ **字幕選項**。

- **語言**：中文（台灣）、中文（简体）、English、日本語、한국어。
- **中英夾雜**：選「中文＋English（混合）」（macOS 26 以上），認得 Claude、Gemini、ChatGPT 等常見名稱。
- **位置**：螢幕上緣或下緣。
- **匯出**：.srt、.vtt 或 .txt。錄影時開著字幕，錄完可匯出對齊影片時間的 .srt。

語音辨識難免有錯，發給學生前請先看過逐字稿。

### 錄教學影片

按 **⌃5** 錄全螢幕，**⌃⇧5** 錄區域，再按一次停止，剪輯後存檔。

- **老師頭像**：設定 ▸ 錄影 ▸「顯示我的頭像」。可以直接拖到任何位置；沒錄影時也會一直顯示，取消勾選才會關閉相機。
- **暫停**：從選單列或圖形工具列操作。
- **檔案太大**：在設定 ▸ 錄影把大小改成 1080p。
- **忘了存檔**：沒存的錄影會先保留，下次開啟 TeachLens 時提醒你。

### 截圖、擷取文字

按 **⌃6** 之後：拖曳選範圍、點一下選視窗、按 Return 截全螢幕、按 R 重複上次範圍。

- **⌃⌥6**：把畫面上的文字或 QR 碼讀進剪貼簿。
- **⌃8**：選範圍後慢慢捲動，拼成一張長圖。
- 選單列 ▸ **剪貼簿**：找回最近的截圖、存常用文字，或把連結變成大型 QR 碼給學生掃描。

### 計時

- **課堂倒數（⌃⇧T）**：右上角的小計時，不遮住畫面，預設 3 分鐘。其他時間從工具列「計時」選。
- **休息計時器（⌃3）**：全螢幕倒數，可換背景和提示音。

### 切換整組設定

選單列 ▸ **課程模式**：

| 模式 | 會開啟 |
|---|---|
| 講解 | 快捷鍵顯示、游標光圈、字幕 |
| 程式示範 | 每個按鍵與歷史（字較大）、游標光圈 |
| 重點強調 | 聚光燈 |
| 休息 | 休息計時器 |

調好自己的設定後，用 **將目前設定存成模式…** 保存，也能匯出給其他老師使用。

> [!WARNING]
> 「程式示範」會顯示你按的每一個鍵。切換後不要輸入私人內容。

### 用滑鼠操作，不記快捷鍵

<img src="docs/screenshots/21-floating-toolbar.png" align="right" height="300" alt="展開的圖形工具列">

選單列 ▸ **圖形工具列**，螢幕右下角會出現圓形按鈕，按一下展開工具。

- 可拖到螢幕任何地方，位置會記住。
- 在「更多 ▸ 自訂工具列」選擇要放哪些工具和按鈕大小。
- 工具列不會錄進 TeachLens 的影片。但在會議軟體分享整個螢幕時，學生可能看得到，不用時收合即可。

<br clear="right">

### 自動打字示範

讓 TeachLens 替你打出準備好的文字或程式碼，示範時不怕打錯。

1. 把內容存成純文字檔（UTF-8），在設定 ▸ 自動打字選擇檔案。
2. 點一下要輸入的位置，按 **⌃7** 開始，按 **Esc** 停止。

切到其他 App 會自動暫停，回來就繼續。

### 使用第二個螢幕

按 **⌃9** 把目前的螢幕鏡像到另一個螢幕，**⌃⇧9** 只鏡像區域，**⌃⌥9** 只鏡像一個視窗。再按一次停止。

## 常見問題

**按鍵沒有顯示？**
確認「輸入監控」已允許 TeachLens，然後重新打開 TeachLens。預設只顯示快捷鍵，單純打字不會出現；要全部顯示，到設定 ▸ 按鍵與游標改成「每個鍵」。

**已經允許螢幕錄製，卻一直跳出要求？**
先重新打開 TeachLens。還是不行，就在系統設定的清單裡移除 TeachLens，再重新加入。

**學生看不到按鍵、聚光燈或字幕？**
會議軟體要分享「整個螢幕」。有兩個螢幕時，到設定 ▸ 按鍵與游標確認「分享中的螢幕」。

**字幕沒有反應？**
確認「麥克風」和「語音辨識」都已允許，並檢查字幕語言。用總覽與測試的「試試麥克風」確認有收到聲音。

**按快捷鍵沒反應？**
可能被其他 App 佔用。到總覽與測試最下方的「快捷鍵接收測試」按一次，沒有出現名稱就換一組快捷鍵。

**下載後打不開，或顯示「已損毀」？**
請從本專案的[下載頁](https://github.com/FW1201/TeachLens/releases/latest)重新下載。1.3.0 之前的版本沒有經過 Apple 公證，請改用最新版。

**介面怎麼換成英文？**
設定 ▸ 一般 ▸ 語言，切換後立即生效。

**為什麼不在 App Store？**
App Store 的限制會讓自動打字等功能無法使用，所以只在 GitHub 發布。

## 出處與授權

**Fork 開發：[數位敘事力期刊 Journal of Digital Narrative](https://www.facebook.com/Journal.of.Digital.Narrative)**

TeachLens 的 macOS 應用程式主體改作自 Microsoft 的 ZoomIt for Mac。按鍵與滑鼠顯示功能源自 Rahul Mula 的 Keyviz，並以 Swift 重新實作。GitHub 上的儲存庫源自 Keyviz。

| 專案 | 作者 | 授權 | 用途 |
|---|---|---|---|
| [ZoomIt for Mac](https://github.com/microsoft/Zoomit-Mac) | Microsoft Corporation | MIT | App 主體：放大、畫筆、計時器、截圖、錄影（上游 commit `45e15ac`） |
| [Keyviz](https://github.com/mulaRahul/keyviz) | Rahul Mula | GPL-3.0 | 按鍵與滑鼠顯示（以 Swift 重寫；原始碼保留於 [`Legacy/keyviz/`](Legacy/keyviz/)） |

TeachLens 整體以 **GNU GPL-3.0** 授權（[LICENSE](LICENSE)），ZoomIt for Mac 的 MIT 授權全文見 [ThirdParty/ZoomIt-Mac-LICENSE.txt](ThirdParty/ZoomIt-Mac-LICENSE.txt)，完整說明見 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。TeachLens 與 Microsoft、Sysinternals、Keyviz 專案無隸屬或背書關係。

想自己建置或參與開發，請見 [開發者文件](docs/DEVELOPMENT.md)。
