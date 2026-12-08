"""A local page in a one-use Chrome profile; only test coordinates and booleans leave it."""
import pathlib
import sys
import time

from playwright.sync_api import sync_playwright

root = pathlib.Path(sys.argv[1])
token = sys.argv[2]
page_file = root / "selection.html"
page_file.write_text(f"""<!doctype html><meta charset="utf-8"><title>{token}</title>
<style>body{{margin:32px;font:20px/28px Menlo,monospace}}
p{{margin:0 0 24px;white-space:pre}}textarea{{resize:none;margin:0;padding:0;
width:425px;height:28px;border:0;font:inherit}}</style>
<p><span id="body">{token}-body</span></p><textarea id="input">{token}-input</textarea>""")
with sync_playwright() as playwright:
    profile = root / "profile"
    profile.mkdir(mode=0o700)
    import subprocess
    process = subprocess.Popen(
        ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "--user-data-dir="+str(profile),
         "--remote-debugging-address=127.0.0.1", "--remote-debugging-port=0", "--no-first-run",
         "--no-default-browser-check", "--disable-sync", "--disable-background-networking",
         "--disable-component-update", "--window-size=620,380", "--app="+page_file.as_uri()],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        active=profile/"DevToolsActivePort"
        deadline=time.monotonic()+12
        while not active.exists():
            if process.poll() is not None or time.monotonic()>deadline: raise RuntimeError("fixture Chrome unavailable")
            time.sleep(.05)
        port=active.read_text().splitlines()[0]
        browser=playwright.chromium.connect_over_cdp("http://127.0.0.1:"+port)
        pages=browser.contexts[0].pages
        page=next(p for p in pages if p.url==page_file.as_uri())
        (root/"source.pid").write_text(str(process.pid))
        seq=""
        while not (root/"stop").exists() and process.poll() is None:
            command=(root/"source.in").read_text() if (root/"source.in").exists() else ""
            if command and command!=seq:
                seq=command
                i, action, surface=seq.split()
                assert surface in ("body","input")
                if action=="show":
                    page.bring_to_front()
                    result="ok"
                elif action=="geometry":
                    values=page.locator("#"+surface).evaluate("""n => {
                      const r=n.getBoundingClientRect(),c=document.createElement('canvas').getContext('2d');
                      c.font=getComputedStyle(n).font;const w=n.id==='input'?c.measureText(n.value).width:r.width;
                      const x=screenX+(outerWidth-innerWidth)/2,y=screenY+outerHeight-innerHeight;
                      return [x+r.x+.5,y+r.y+r.height/2,x+r.x+w+1,y+r.y+r.height/2]}""")
                    result=" ".join(str(v) for v in values)
                elif action=="drag":
                    bounds=page.locator("#"+surface).evaluate("""n => {
                      const r=n.getBoundingClientRect(),c=document.createElement('canvas').getContext('2d');
                      c.font='20px Menlo';return [r.left,r.top+r.height/2,n.id==='input'?c.measureText(n.value).width:r.width]}""")
                    x,y,width=bounds
                    page.mouse.move(x+.2,y)
                    page.mouse.down()
                    page.mouse.move(x+width+1,y,steps=9)
                    page.mouse.up()
                    result="ok"
                elif action=="selected":
                    match=page.locator("#"+surface).evaluate("""n => n.id==='input'
                      ? document.activeElement===n && n.selectionStart===0 && n.selectionEnd===n.value.length
                      : getSelection().toString()===n.textContent""")
                    result="ok" if match else "mismatch"
                (root/("source."+i)).write_text(result)
            time.sleep(.02)
    finally:
        process.terminate()
        try: process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
