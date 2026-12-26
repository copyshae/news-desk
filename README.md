# 新聞台

Windows 桌面視窗程式：讀取 [Google 新聞（台灣繁中）](https://news.google.com/home?hl=zh-TW&gl=TW&ceid=TW%3Azh-Hant) 的公開 RSS，依分類瀏覽，並用本機語音朗讀標題。

## 功能

- 分類：焦點、台灣、國際、商業、科技、科學、娛樂、體育、健康
- 清單顯示標題、來源、時間；可搜尋
- 右側顯示相關標題（RSS 摘要）
- 選取新聞後載入原文相關圖片；點大圖、縮圖或「開啟圖片」可打開原圖
- 朗讀選取、連續朗讀本分類、暫停、停止、調整語速
- 雙擊或按「開啟原文」在瀏覽器打開

新聞內容來自 Google 新聞 RSS，僅供個人閱讀。完整內文請開原文網站。

## 使用

1. 雙擊桌面 `新聞台.cmd`
2. 左側選分類
3. 點一則新聞後可看相關圖片；點大圖、縮圖或「開啟圖片」打開原圖
4. 按「朗讀這則」，或按「連續朗讀」聽完整分類標題

需要連網。朗讀使用 Windows 內建語音（本機已有 Microsoft Hanhan Desktop 中文語音）。

## 安裝／換機

```powershell
powershell -ExecutionPolicy Bypass -File .\install-news-desk.ps1
```

會把程式複製到桌面 `新聞台程式`，並建立 `新聞台.cmd`。

若啟動失敗，桌面會出現 `新聞台錯誤.txt`。

## 原始檔

| 檔案 | 用途 |
|------|------|
| `news-desk-app.ps1` | 視窗程式本體 |
| `install-news-desk.ps1` | 安裝到桌面 |
