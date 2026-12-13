# 鸽子下载 · iOS（网盘聚合版）

把开源项目 [GeZi-downloader](https://github.com/huaotem-bot/GeZi-downloader) 的能力重写成原生 iOS App，
并接入 [PanHub](https://github.com/wu529778790/panhub.shenzjd.com) 网盘聚合搜索：
搜到资源后，夸克 / UC / 迅雷可直接进解析下载，阿里现阶段复制口令（下载移植中）。

本项目是 [GeZiIOS](https://github.com/wsntmnh/GeZiIOS) 的衍生作品（原生 SwiftUI 底座），
搜索部分按 PanHub 开源前端公开的接口协议用 Swift 原生重写客户端，不含其前端代码。

## 能做什么

- **网盘搜索**：关键词聚合搜索（PanHub 官方接口 `GET /api/search.stream`，SSE 流式返回），
  结果按平台分组展示，可按网盘类别筛选，达到每轮上限可「继续搜索」
- **夸克 / UC / 迅雷打通**：点「解析下载」经官方 `POST /api/transfer` 换回分享链接（含提取码），
  直接喂给解析流程：列目录（可进子文件夹）→ 取文件直链 → 分段下载
- **搜索匿名票据**：走 wx-auth 官方流程申请 `x-anon-ticket` 并缓存复用，
  不带票据服务端只回「资源已被保护」占位结果，占位会被识别、换票重试，
  仍占位则提示登录，绝不把占位当真实结果展示
- **迅雷云盘**：App 内网页登录迅雷官方站，凭证（access/refresh token、
  网页 captcha、两份 deviceid）存 Keychain；分享列目录走
  `/drive/v1/share` + `/drive/v1/share/detail`（带 pass_code_token），
  取直链先转存到自己网盘的 `GeZi` 文件夹再取链，下载完成/删除任务时
  自动清理转存副本；captcha 按 token 体系自动刷新（网页体系由隐藏
  WKWebView 让官方站生成，App 体系走 captcha/init 签名申请），
  401 自动用 refresh_token 刷新一次
- **阿里 / 其他平台**：搜索结果照常展示，点「复制链接」拿到各盘官方口令；
  阿里下载（账号登录 + 签名移植）是后续阶段，接入点预留在
  `GeZi/PanHubAPI.swift` 的 `PanHubAction.of(platform:)`
- **PanHub 登录**：App 内 WKWebView 打开官方站完成微信登录（关注公众号 + 验证码），
  登录 token（`wxauth-token` Cookie）存入 Keychain，搜索/获取请求以
  `Authorization: Bearer` 携带；未登录可搜索，获取链接时需登录，401 会自动吊起登录并重试
- 粘贴夸克 / UC / 迅雷 / 阿里分享链接解析：整段分享文案也能直接粘，
  四家链接与提取码（pwd 参数 / 提取码：xxxx 等）自动识别；
  阿里识别后明确提示下载接入中并可复制链接
- 8 路（可调）分段下载，暂停 / 继续 / 删除，任务和进度本地持久化
- 下载完成文件落在 App 文档目录 `下载`，可直接播放、预览、分享给其它 App

## 不做什么

- 阿里云盘的下载：需要账号登录与签名，后续阶段移植，这一版先复制口令
- 迅雷手机号短信/密码登录（安卓协议）：这一版走网页登录，账号登录后续再议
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
