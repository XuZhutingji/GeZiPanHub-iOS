# 鸽子下载 · iOS（网盘聚合版）

把开源项目 [GeZi-downloader](https://github.com/huaotem-bot/GeZi-downloader) 的能力重写成原生 iOS App，
并接入 [PanHub](https://github.com/wu529778790/panhub.shenzjd.com) 网盘聚合搜索：
搜到资源后，夸克 / UC 可直接进解析下载，阿里 / 迅雷现阶段复制口令（下载移植中）。

本项目是 [GeZiIOS](https://github.com/wsntmnh/GeZiIOS) 的衍生作品（原生 SwiftUI 底座），
搜索部分按 PanHub 开源前端公开的接口协议用 Swift 原生重写客户端，不含其前端代码。

## 能做什么

- **网盘搜索**：关键词聚合搜索（PanHub 官方接口 `GET /api/search.stream`，SSE 流式返回），
  结果按平台分组展示，可按网盘类别筛选，达到每轮上限可「继续搜索」
- **夸克 / UC 打通**：点「解析下载」经官方 `POST /api/transfer` 换回分享链接（含提取码），
  直接喂给现有解析流程：取分享凭证 → 列目录（可进子文件夹、分页加载）→ 取文件直链
- **阿里 / 迅雷 / 其他平台**：搜索结果照常展示，点「复制链接」拿到各盘官方口令；
  阿里、迅雷的下载（账号登录 + 签名移植）是后续阶段，接入点已预留在
  `GeZi/PanHubAPI.swift` 的 `PanHubAction.of(platform:)`
- **PanHub 登录**：App 内 WKWebView 打开官方站完成微信登录（关注公众号 + 验证码），
  登录 token（`wxauth-token` Cookie）存入 Keychain，搜索/获取请求以
  `Authorization: Bearer` 携带；未登录可搜索，获取链接时需登录，401 会自动吊起登录并重试
- 粘贴夸克 / UC 分享链接解析（整段分享文案也能直接粘），免转存取直链
- 8 路（可调）分段下载，暂停 / 继续 / 删除，任务和进度本地持久化
- 下载完成文件落在 App 文档目录 `下载`，可直接播放、预览、分享给其它 App

## 不做什么

- 阿里云盘、迅雷云盘的下载：需要账号登录与签名，后续阶段移植，这一版先复制口令
- 绕过 PanHub 登录或限频：登录走官方站流程，接口只调官方服务
- 上架 / 售卖：仅供自用，出未签名 IPA 后用自己的 Apple ID 签名安装

## 构建

CI 产出未签名 ipa（`.github/workflows/build-ipa.yml`，Actions 里手动 Run workflow）：
`xcodebuild -project GeZi.xcodeproj -scheme GeZi -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO`

本地若改动了文件清单，重新生成工程：
`python3 tools/gen_project.py`

## 许可

- 本仓库是 GeZi-downloader / GeZiIOS 的衍生作品，同样以 **AGPL-3.0** 发布，见 `LICENSE` 与 `NOTICE`。
- PanHub 前端为 **PolyForm Noncommercial License 1.0.0**（非商业许可）：
  本项目的搜索客户端按其公开接口协议原生重写，仅供个人非商业自用，
  不得用于商业用途；PanHub 名称、接口与数据归其官方服务所有。
- 仅用于下载你本人有权访问的内容。
