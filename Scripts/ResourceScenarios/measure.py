#!/usr/bin/env python3
"""Compare controlled per-scenario CPU/footprint and verify helper release. Each round is a fresh process."""
import argparse
import datetime
import importlib.util
import json
import os
from pathlib import Path
import selectors
import statistics
import subprocess
import time

src=Path(__file__).resolve().parents[1]/'resource-profile.py'
spec=importlib.util.spec_from_file_location('xtools_metrics',src)
metrics=importlib.util.module_from_spec(spec)
spec.loader.exec_module(metrics)


def receive(p,seconds=6):
    with selectors.DefaultSelector() as wait:
        wait.register(p.stdout,selectors.EVENT_READ)
        if not wait.select(seconds): raise RuntimeError('Fixture did not answer')
        line=p.stdout.readline().decode().strip()
    if not line or line.startswith('ERROR'): raise RuntimeError(line or 'Fixture stopped')
    return line


def run_round(a,mode):
    p=subprocess.Popen([a.bundle/'Contents/MacOS/XTools',mode],stdin=subprocess.PIPE,stdout=subprocess.PIPE)
    try:
        assert receive(p)=='READY'
        before=metrics.snapshot(a.snapshot,a.bundle,[])
        start=time.monotonic()
        last=start
        old={(proc['pid'],proc['start']):proc['cpu_seconds'] for proc in before['processes']}
        memory=[]; total_cpu=0; cpus=[]; names=set(); windows=set()
        def collect():
            nonlocal old,last,total_cpu
            state=metrics.snapshot(a.snapshot,a.bundle,[])
            now=time.monotonic()
            new={(x['pid'],x['start']):x['cpu_seconds'] for x in state['processes']}
            elapsed=sum(max(0,cpu-old.get(key,0)) for key,cpu in new.items())
            names.update(x['name'] for x in state['processes'])
            windows.add(state['visible_windows'])
            cpus.append(100*elapsed/(now-last)); total_cpu+=elapsed
            memory.append(sum(x['footprint'] for x in state['processes'])/metrics.MIB)
            old=new; last=now
            return state
        p.stdin.write(b'g');p.stdin.flush()
        if mode=='index':
            with selectors.DefaultSelector() as wait:
                wait.register(p.stdout,selectors.EVENT_READ)
                while not wait.select(.15):
                    collect()
                    if time.monotonic()-start>90:raise RuntimeError('Cold scan timed out')
            result=receive(p)
            assert result.startswith('DONE')
        else:
            result=receive(p)
            assert result.startswith('ACTIVE')
            while time.monotonic()-start<(60 if mode=='idle' else a.seconds):
                time.sleep(min(.5,max(0,(60 if mode=='idle' else a.seconds)-(time.monotonic()-start))));collect()
        collect()
        elapsed=last-start
        p.stdin.write(b's');p.stdin.flush()
        stopped=receive(p)
        assert stopped.startswith('STOPPED')
        frames=int(stopped.split()[1])
        if mode=='preview' and frames < a.seconds*12: raise RuntimeError(f'Preview did not render: {frames} frame updates')
        if mode=='idle' and windows!={0}: raise RuntimeError(f'Idle fixture has visible windows: {windows}')
        if 'XTools' not in names or (mode=='fan' and 'XToolsFan' not in names) or (mode in ('idle','preview') and 'XToolsTouch' not in names): raise RuntimeError(f'Missing component in {mode}: {names}')
        end=time.monotonic()+4
        while True:
            alive=metrics.snapshot(a.snapshot,a.bundle,[])['processes']
            if sorted(x['name'] for x in alive)==['XTools']:break
            if time.monotonic()>end: raise RuntimeError(f'Unexpected processes after closing: {alive}')
            time.sleep(.1)
        return {'elapsed_s':elapsed,'cpu_pct':100*total_cpu/elapsed,'median_mib':statistics.median(memory),
                'peak_mib':max(memory),'peak_cpu_pct':max(cpus),'roles':sorted(names),
                'result':result,'preview_frames':frames,'helpers_after_close':0,'observed_visible_windows':sorted(windows)}
    finally:
        p.stdin.close()
        try:p.wait(timeout=4)
        except subprocess.TimeoutExpired:p.terminate();p.wait(timeout=3)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle',type=Path);parser.add_argument('snapshot',type=Path)
    parser.add_argument('output',type=Path);parser.add_argument('--rounds',type=int,default=5)
    parser.add_argument('--seconds',type=int,default=6)
    parser.add_argument('--baseline',type=Path,help='相同场景、机器、系统和采样设置的既有 JSON')
    parser.add_argument('--scenarios', nargs='+', choices=['idle','preview','index','fan'], default=['idle','preview','index','fan'])
    a=parser.parse_args()
    if a.seconds<1 or a.rounds<1: parser.error('rounds and seconds must be positive')
    data={'date':datetime.datetime.now().astimezone().isoformat(),'model':subprocess.check_output(['sysctl','-n','hw.model'],text=True).strip(),
          'macos':subprocess.check_output(['sw_vers','-productVersion'],text=True).strip(),
          'source_commit':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),'round_count':a.rounds,'sample_seconds':a.seconds,
          'method':'Offscreen component fixture; Finder extension and the installed host are excluded. Full scans use no AX and an empty process-local cache; the OS disk cache may be warm. Preview draws four generated points at 30 Hz and includes the read-only device helper.','scenarios':{}}
    data['uncommitted_sources']=bool(subprocess.check_output(['git','status','--porcelain'],text=True).strip())
    baseline=json.loads(a.baseline.read_text()) if a.baseline else None
    if baseline:
        for key in ('model','macos','round_count','sample_seconds','method'):
            if data[key] != baseline[key]: parser.error('测量条件不匹配：'+key)
    review=False
    for mode in a.scenarios:
        rounds=[]
        for n in range(a.rounds):
            rounds.append(run_round(a,mode));print(mode,n+1,rounds[-1],flush=True)
        data['scenarios'][mode]={'rounds':rounds,'summary':metrics.summarize(rounds)}
        if baseline:
            if mode not in baseline['scenarios']: parser.error('基线缺少场景：'+mode)
            prev=baseline['scenarios'][mode]['summary']; current=data['scenarios'][mode]['summary']
            delta=current['cpu_pct']['p50']-prev['cpu_pct']['p50']
            ratio=current['median_mib']['p50']/max(.001,prev['median_mib']['p50'])-1
            needs_review=delta>.5 or ratio>.2
            review|=needs_review
            data['scenarios'][mode]['comparison']={'cpu_change_pp':delta,'memory_change_fraction':ratio,'review_before_release':needs_review}
        a.output.parent.mkdir(parents=True,exist_ok=True)
        a.output.write_text(json.dumps(data,ensure_ascii=False,indent=2))
    if review: raise SystemExit(2)
if __name__=='__main__':main()
