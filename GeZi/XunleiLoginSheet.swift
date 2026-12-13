import SwiftUI
import WebKit

// MARK: - 迅雷网页登录
//
// WKWebView 打开迅雷官方站 pan.xunlei.com（桌面 UA，否则会被导向
// App 推广页），用户扫码/账号登录后，轮询 localStorage 读回凭证：
// - credentials_<webClientId>[@<sub>]：JSON，含 access_token /
//   refresh_token / sub（sub 另存 current_sub）
// - captcha_<aud>：网页自己签发的 captcha（含 token / expires_at），
//   过期的不能带，否则反而被判无效
// - deviceid：localStorage 那份 wdi10.<64hex> 为首选，Cookie 里
//   div101.<32hex> 为备用，两份都存（服务端认哪份取决于 captcha
//   是用哪份签的，失败时换另一份重试，见 XunleiAPI.send）
// 依据上游 WebLoginWindow.cs 的 XunleiTokenScript 与
// XunleiCaptchaFetcher.cs；这里改成返回 JSON 字符串方便 Swift 解析。
// 与登录页共用 WKWebsiteDataStore.default()，隐藏取码器才能读到
// 同一份登录态与 deviceid（成对签发，换存储就对不上）。

enum XunleiWebScript {
    static let desktopUA = XunleiConst.desktopUA

    /// 读登录凭证 + captcha + 两份 deviceid，返回 JSON 字符串；没登录返回空串
    static let credentialScript = """
    (function(){
      try{
        var CID='\(XunleiConst.webClientId)';
        function get(store,key){ try{ return store.getItem(key); }catch(e){ return null; } }
        function raw(k){
          var v=get(localStorage,k);
          if(v) return v;
          return get(sessionStorage,k)||null;
        }
        function allKeys(){
          var out=[];
          try{ for(var i=0;i<localStorage.length;i++) out.push(localStorage.key(i)); }catch(x){}
          try{ for(var j=0;j<sessionStorage.length;j++) out.push(sessionStorage.key(j)); }catch(x){}
          return out;
        }
        function parseObj(v){
          if(!v||typeof v!=='string') return null;
          try{ var o=JSON.parse(v); return (o&&typeof o==='object')?o:null; }
          catch(e){ return null; }
        }
        function hasToken(o){
          return !!(o&&typeof o==='object'&&(o.access_token||o.accessToken||o.token));
        }
        function deep(o,d){
          if(!o||d>4) return null;
          if(typeof o==='string'){
            var p=parseObj(o);
            return p?deep(p,d+1):null;
          }
          if(Array.isArray(o)){
            for(var i=0;i<o.length;i++){
              var r=deep(o[i],d+1);
              if(hasToken(r)) return r;
            }
            return null;
          }
          if(typeof o!=='object') return null;
          if(hasToken(o)) return o;
          var names=['credentials','token','data','auth','value'];
          for(var k=0;k<names.length;k++){
            if(o[names[k]]){
              var r2=deep(o[names[k]],d+1);
              if(hasToken(r2)) return r2;
            }
          }
          return null;
        }
        function str(o,names){
          for(var i=0;i<names.length;i++){
            var v=o[names[i]];
            if(typeof v==='string'&&v.trim()) return v.trim();
          }
          return '';
        }
        function good(t){
          if(!t||typeof t!=='string') return '';
          t=t.trim();
          if(t.length<16) return '';
          if(t==='null'||t==='undefined') return '';
          return t;
        }
        var sub=raw('current_sub')||'';
        var cands=[];
        if(sub) cands.push('credentials_'+CID+'@'+sub);
        cands.push('credentials_'+CID);
        var o=null;
        for(var i=0;i<cands.length;i++){
          var p=deep(parseObj(raw(cands[i])),0);
          if(hasToken(p)){ o=p; break; }
        }
        if(!o){
          var ks=allKeys();
          for(var j=0;j<ks.length;j++){
            var k=(''+ks[j]).toLowerCase();
            if(k.indexOf('credential')<0&&k.indexOf('xunlei')<0) continue;
            var p2=deep(parseObj(raw(ks[j])),0);
            if(hasToken(p2)){ o=p2; break; }
          }
        }
        if(!o) return '';
        var at=good(str(o,['access_token','accessToken','token']));
        if(!at) return '';
        var rt=good(str(o,['refresh_token','refreshToken']));
        var sb=str(o,['sub'])||sub;
        var cap='';
        try{
          var ckeys=['captcha_'+CID];
          var allks=allKeys();
          for(var q=0;q<allks.length;q++){
            var qk=(''+allks[q]);
            if(qk.lastIndexOf('captcha_',0)===0) ckeys.push(qk);
          }
          for(var r=0;r<ckeys.length&&!cap;r++){
            var c=parseObj(raw(ckeys[r]));
            if(c&&c.token){
              var exp=c.expires_at?Date.parse(c.expires_at):0;
              if(!exp||exp>Date.now()) cap=good(''+c.token);
            }
          }
        }catch(e){}
        var dev='';
        try{ var dv=raw('deviceid'); if(dv) dev=good(''+dv); }catch(e){}
        var alt='';
        try{
          var cs=(''+document.cookie).split(';');
          for(var m=0;m<cs.length;m++){
            var d=cs[m].replace(/^\\s+/,'');
            if(d.indexOf('deviceid=')===0){ alt=good(d.substring(9)); break; }
          }
        }catch(e){}
        if(!dev){ dev=alt; alt=''; }
        return JSON.stringify({at:at,rt:rt,sb:sb,dev:dev,alt:alt,cap:cap});
      }catch(e){ return ''; }
    })()
    """

    /// 只读 captcha 与两份 deviceid（隐藏取码器用），返回 JSON 字符串
    static func captchaScript(clientId: String) -> String {
        """
        (function(){
          try{
            var CID='\(clientId)';
            function raw(k){
              try{ var v=localStorage.getItem(k); if(v) return v; }catch(e){}
              try{ return sessionStorage.getItem(k)||null; }catch(e){ return null; }
            }
            function parseObj(v){
              if(!v||typeof v!=='string') return null;
              try{ var o=JSON.parse(v); return (o&&typeof o==='object')?o:null; }
              catch(e){ return null; }
            }
            var cap='';
            var ckeys=['captcha_'+CID];
            try{
              for(var i=0;i<localStorage.length;i++){
                var k=localStorage.key(i);
                if(k&&k.lastIndexOf('captcha_',0)===0) ckeys.push(k);
              }
            }catch(e){}
            for(var r=0;r<ckeys.length&&!cap;r++){
              var c=parseObj(raw(ckeys[r]));
              if(c&&c.token){
                var exp=c.expires_at?Date.parse(c.expires_at):0;
                if(!exp||exp>Date.now()) cap=(''+c.token).trim();
                else { try{ localStorage.removeItem(ckeys[r]); }catch(e){} }
              }
            }
            var dev=raw('deviceid')||'';
            var alt='';
            try{
              var cs=(''+document.cookie).split(';');
              for(var m=0;m<cs.length;m++){
                var d=cs[m].replace(/^\\s+/,'');
                if(d.indexOf('deviceid=')===0){ alt=d.substring(9).trim(); break; }
              }
            }catch(e){}
            if(!dev){ dev=alt; alt=''; }
            return JSON.stringify({cap:cap,dev:dev,alt:alt});
          }catch(e){ return ''; }
        })()
        """
    }

    static func parseCredential(_ json: String) -> XunleiCredential? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any],
              let at = dict["at"] as? String, !at.isEmpty else { return nil }
        return XunleiCredential(
            accessToken: at,
            refreshToken: dict["rt"] as? String ?? "",
            sub: dict["sb"] as? String ?? "",
            deviceId: dict["dev"] as? String ?? "",
            altDeviceId: dict["alt"] as? String ?? "",
            captchaToken: dict["cap"] as? String ?? "")
    }
}

struct XunleiLoginSheet: View {
    let onDone: (XunleiCredential) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var credential: XunleiCredential?
    @State private var hint = "在下面登录迅雷（可扫码），登录完点右上角「保存并关闭」"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: credential != nil
                          ? "checkmark.seal.fill" : "info.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(credential != nil ? Theme.brand : Theme.ink3)
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(credential != nil ? Theme.brand : Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Theme.brandSoft)

                XunleiWebLoginView { cred in
                    if credential == nil {
                        hint = "看起来已登录，点右上角「保存并关闭」"
                    }
                    credential = cred
                }
            }
            .navigationTitle("登录迅雷云盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存并关闭") {
                        if let credential = credential { onDone(credential) }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(credential == nil)
                }
            }
        }
    }
}

private struct XunleiWebLoginView: UIViewRepresentable {
    let onCredential: (XunleiCredential) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = XunleiWebScript.desktopUA
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: URL(string: "https://pan.xunlei.com/")!,
                            cachePolicy: .reloadIgnoringLocalCacheData))
        context.coordinator.start(web: web, onCredential: onCredential)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var timer: Timer?
        private weak var web: WKWebView?
        private var onCredential: ((XunleiCredential) -> Void)?

        func start(web: WKWebView,
                   onCredential: @escaping (XunleiCredential) -> Void) {
            self.web = web
            self.onCredential = onCredential
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) {
                [weak self] _ in self?.sniff()
            }
        }

        deinit { timer?.invalidate() }

        private func sniff() {
            guard let web = web else { return }
            web.evaluateJavaScript(XunleiWebScript.credentialScript) {
                [weak self] result, _ in
                guard let json = result as? String, !json.isEmpty,
                      let cred = XunleiWebScript.parseCredential(json) else {
                    return
                }
                DispatchQueue.main.async { self?.onCredential?(cred) }
            }
        }
    }
}

// MARK: - 隐藏取码器（网页 captcha 刷新）
//
// 网页 token 的 captcha 只能由网页自己生成：隐藏 WKWebView 打开
// pan.xunlei.com（与登录页同一 websiteDataStore），等网页把新的
// captcha_<clientId> 写进 localStorage 后连同 deviceid 成对读回。
// 依据上游 XunleiCaptchaFetcher.cs：过期 captcha 先删掉逼网页重签，
// 设备号 localStorage 与 Cookie 两份都带回。

@MainActor
final class XunleiWebCaptchaFetcher {
    static let shared = XunleiWebCaptchaFetcher()

    private var webView: WKWebView?
    private var fetching = false

    func fetch(clientId: String) async
        -> (captcha: String, deviceId: String, altDeviceId: String)? {
        // 串行化：并发打开多个隐藏页会互相覆盖 localStorage 里的 captcha
        while fetching {
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        fetching = true
        defer {
            fetching = false
            webView?.stopLoading()
            webView = nil
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844),
                            configuration: config)
        web.customUserAgent = XunleiWebScript.desktopUA
        webView = web
        web.load(URLRequest(url: URL(string: "https://pan.xunlei.com/")!,
                            cachePolicy: .reloadIgnoringLocalCacheData))

        // 最多等约 20 秒：网页打开后会自己写 captcha，轮询读回
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let json = await evaluate(web, XunleiWebScript.captchaScript(clientId: clientId))
            guard let json = json, !json.isEmpty,
                  let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let dict = obj as? [String: Any] else { continue }
            let cap = dict["cap"] as? String ?? ""
            let dev = dict["dev"] as? String ?? ""
            let alt = dict["alt"] as? String ?? ""
            if !cap.isEmpty {
                return (cap, dev, alt)
            }
        }
        return nil
    }

    private func evaluate(_ web: WKWebView, _ script: String) async -> String? {
        await withCheckedContinuation { continuation in
            web.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result as? String)
            }
        }
    }
}
