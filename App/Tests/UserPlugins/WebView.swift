import AppKit
import WebKit

@MainActor enum WebTests {
    static func storage(_ library: PluginLibrary) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -8500, y: -8500, width: 510, height: 360),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer {
            window.orderOut(nil)
            window.close()
        }
        for (i, id) in ["test.one", "test.two", "test.one"].enumerated() {
            let entry = library.enabled.first { $0.id == id }!
            let session = PluginWebSession(item: entry, library: library)
            let view = try await session.makeView()
            window.contentView = view
            window.orderBack(nil)
            defer {
                session.invalidate()
                window.contentView = nil
            }
            try await PluginRuntimeTests.requireEventually("存储页加载") {
                (try? await view.evaluateJavaScript("document.querySelectorAll('#strip button').length===5") as? Bool) == true
            }
            let value = try await view.callAsyncJavaScript(
                """
                const call=(method,params)=>window.webkit.messageHandlers.xtools.postMessage({v:1,method,params});
                const key='shared-key';
                let previous=await call('storage.get',{key});
                await call('storage.set',{key,value:'保存成功'});
                if(await call('storage.get',{key})!=='保存成功')return 'incorrect';
                try {await call('storage.set',{key:'../other',value:'invalid'});return 'path accepted';}catch{}
                return previous===null ? 'empty' : previous;
                """, arguments: [:], in: nil, contentWorld: .page)
            precondition(value as? String == (i == 2 ? "保存成功" : "empty"))
        }
    }

    static func run(_ library: PluginLibrary, home: URL) async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -8500, y: -8500, width: 570, height: 390),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer {
            window.orderOut(nil)
            window.close()
        }
        for item in library.enabled {
            let session = PluginWebSession(item: item, library: library)
            let view = try await session.makeView()
            window.contentView = view
            window.orderBack(nil)
            defer {
                session.invalidate()
                window.contentView = nil
            }
            let isBell = item.id == "example.class-bell"
            let selector =
                isBell
                ? "document.querySelector('#result')?.textContent === '尚未开启提醒。'"
                : "document.querySelectorAll('#strip button').length === 5"
            try await PluginRuntimeTests.requireEventually("网页加载 " + item.id) {
                (try? await view.evaluateJavaScript(selector) as? Bool) == true
            }
            func js(_ script: String) async throws -> String {
                let v = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
                return String(describing: v ?? "nil")
            }
            let blocked = try await js(
                """
                let event=false; document.addEventListener('securitypolicyviolation',e=>{if(e.effectiveDirective.startsWith('script-src'))event=true});
                const s=document.createElement('script'); s.textContent='window.injected=true'; document.body.append(s);
                await new Promise(r=>setTimeout(r,150));
                return event && !window.injected ? 'blocked':'not blocked';
                """)
            precondition(blocked == "blocked")
            let denied = try await js(
                """
                const call = (method,params={})=>window.webkit.messageHandlers.xtools.postMessage({v:1,method,params});
                let count=0;
                for (const method of ['shell','storage.get']) {try {await call(method,{key:'q'});}catch{count++;}}
                try{await window.webkit.messageHandlers.xtools.postMessage({v:1,method:'weekly.list',id:'fake',params:{}});}catch{count++;}
                return String(count);
                """)
            precondition(denied == "3")
            if isBell {
                let invalid = try await js(
                    """
                    const bad={v:1,method:'weekly.replace',params:{zone:'Asia/Shanghai',rules:[{id:'a',at:'25:00',days:[7],title:'错'}]}};
                    try{await window.webkit.messageHandlers.xtools.postMessage(bad);return 'oops'}catch{return 'invalid'}
                    """)
                precondition(invalid == "invalid")
            } else {
                let palette = try await js(
                    """
                    const b=document.querySelector('#strip button');const text=b.textContent;
                    b.click();document.querySelector('#refresh').click();
                    return b.textContent===text && b.getAttribute('aria-pressed')==='true' ? 'locked':'oops'
                    """)
                precondition(palette == "locked")
            }
            session.invalidate()
            precondition(!session.isActive)
        }
        print("PASS · WKWebView loads both real packages, interactions, CSP, unauthorized methods, invalid rules, teardown")
    }
}
