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
<p><span id="body">{token}-body</span></p><textarea id="input">{token}-input</textarea>
<div id="custom" role="group" tabindex="0" aria-label="绘图编辑区" style="width:390px;height:38px;user-select:none">
<canvas aria-hidden="true" width="390" height="38"></canvas></div>""" + """
<script>
const editor = document.querySelector('#custom');
const drawing = editor.querySelector('canvas').getContext('2d');
let word = document.title + '-custom', retainPriorSelection = false;
let began = null, highlighted = false, copies = 0;
function paint() {
  drawing.clearRect(0, 0, 390, 38);
  if (highlighted) { drawing.fillStyle = '#aecbfa'; drawing.fillRect(0, 2, 389, 32); }
  drawing.fillStyle = 'black'; drawing.font = '20px Menlo'; drawing.fillText(word, 1, 25);
}
paint();
editor.onpointerdown = event => {
  event.preventDefault(); editor.focus(); began = event.clientX; highlighted = false;
  if (!retainPriorSelection) {
    const input = document.querySelector('#input');
    input.setSelectionRange(0, 0); getSelection().removeAllRanges(); editor.focus();
  }
  editor.setPointerCapture(event.pointerId); paint();
};
editor.onpointerup = event => {
  highlighted = began !== null && event.clientX - began > 40; began = null; paint();
};
document.addEventListener('copy', event => {
  if (!highlighted || document.activeElement !== editor) return;
  event.preventDefault(); event.clipboardData.setData('text/plain', word); copies++;
});
editor.onkeydown = event => {
  if (highlighted && event.metaKey && event.key.toLowerCase() === 'c') {
    event.preventDefault(); document.execCommand('copy');
  }
};
</script>""")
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
                assert surface in ("body","input","custom","retained")
                target = "custom" if surface == "retained" else surface
                if action=="show":
                    page.bring_to_front()
                    page.evaluate("""surface => { retainPriorSelection = surface==='retained';
                        word=document.title+'-'+surface; copies=0; paint(); }""", surface)
                    result="ok"
                elif action=="geometry":
                    values=page.locator("#"+target).evaluate("""n => {
                      const r=n.getBoundingClientRect(),c=document.createElement('canvas').getContext('2d');
                      c.font=getComputedStyle(n).font;const w=n.id==='custom'?250:n.id==='input'?c.measureText(n.value).width:r.width;
                      const x=screenX+(outerWidth-innerWidth)/2,y=screenY+outerHeight-innerHeight;
                      return [x+r.x+.5,y+r.y+r.height/2,x+r.x+w+1,y+r.y+r.height/2]}""")
                    result=" ".join(str(v) for v in values)
                elif action=="native-copy":
                    result="ok" if page.evaluate("copies === 1") else "mismatch"
                elif action=="state":
                    result=page.evaluate("""() => JSON.stringify({focus:document.activeElement.id,
                      painted:highlighted, emptyDOM:!getSelection().toString(),
                      priorInput:getSelection().toString()===document.querySelector('#input').value})""")
                elif action=="selected":
                    match=page.locator("#"+target).evaluate("""n => n.id==='input'
                      ? document.activeElement===n && n.selectionStart===0 && n.selectionEnd===n.value.length
                      : n.id==='custom' ? document.activeElement===n && highlighted && (retainPriorSelection
                        ? getSelection().toString()===document.querySelector('#input').value : getSelection().toString()==='')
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
