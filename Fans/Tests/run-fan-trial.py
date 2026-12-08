#!/usr/bin/env python3
"""Explicit Mac17,7 thermal experiment. Uses the same consent prompt and pinned helper as XTools."""
import argparse
import concurrent.futures
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import statistics
import subprocess
import tempfile
import textwrap
import threading
import time

ROOT=Path(__file__).resolve().parents[2]
SECONDS=60
WORKERS=4


def out(*args):
    return subprocess.check_output(args,text=True).strip()


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run-approved-trial',action='store_true',required=True,
                        help='3 pairs of auto/maximum, 60 seconds each, four parallel compiler jobs')
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    if args.output.exists(): parser.error('请为本次试验选择新的输出文件以保留既有记录')
    if out('sysctl','-n','hw.model') != 'Mac17,7': parser.error('此实验仅针对已验证的 Mac17,7')
    bundle=Path.home()/'Applications/XTools.app'
    subprocess.run(['codesign','--verify','--deep','--strict',bundle],check=True)
    plist=plistlib.loads((bundle/'Contents/Info.plist').read_bytes())
    helper=bundle/'Contents/Helpers/XToolsFan'
    pin=hashlib.sha256(helper.read_bytes()).hexdigest()
    if plist['CFBundleIdentifier'] != 'local.xtools.app' or pin!=plist['XToolsFanSHA256']:
        parser.error('安装版风扇组件签名或摘要不匹配')
    source=(ROOT/'Fans/FanController.swift').read_text()
    shell=textwrap.dedent(re.search(r'launcher = #"""\n(.*?)\n    """#',source,re.S).group(1))
    script=textwrap.dedent(re.search(r'administratorRequest = """\n(.*?)\n    """',source,re.S).group(1))
    cc=out('xcrun','--find','clang')
    sdk=out('xcrun','--sdk','macosx','--show-sdk-path')
    data={'started':datetime.datetime.now().astimezone().isoformat(),'model':'Mac17,7','macos':out('sw_vers','-productVersion'),
          'app_version':plist['CFBundleShortVersionString'],'helper_sha256':pin,'compiler':out(cc,'--version').splitlines()[0],
          'power':out('pmset','-g','batt').splitlines()[0],'workload':'4 parallel clang -O2 compilations of fixed XTools trackpad capture main.c',
          'seconds':SECONDS,'ambient_c':None,'noise_dba':None,'trials':[]}
    args.output.parent.mkdir(parents=True,exist_ok=True)
    def save():
        tmp=args.output.with_suffix('.partial')
        tmp.write_text(json.dumps(data,ensure_ascii=False,indent=2)); tmp.replace(args.output)
    with tempfile.TemporaryDirectory(prefix='xtools-fan-trial-') as td:
        temp=Path(td)
        for name in ('main.c','GestureRecognizer.h'):
            (temp/name).write_bytes((ROOT/'Gestures/Capture'/name).read_bytes())
        data['source_sha256']={n:hashlib.sha256((temp/n).read_bytes()).hexdigest() for n in ('main.c','GestureRecognizer.h')}
        probe=temp/'sensor'
        subprocess.run([cc,'-isysroot',sdk,'-O2',ROOT/'Fans/Tests/thermal-sample.c',ROOT/'Fans/Hardware/smc.c','-framework','IOKit','-o',probe],check=True)
        def reading():
            return json.loads(out(probe))
        def auto(r):
            return len(r['fans'])==2 and all(f['mode']==0 for f in r['fans'])
        def confirmed(r):
            return len(r['fans'])==2 and all(f['mode']==1 and abs(f['target']-f['maximum'])<=80 for f in r['fans'])
        def two_auto():
            results=[reading()]
            time.sleep(.25)
            results.append(reading())
            return results
        reference=reading()
        if not auto(reference): raise RuntimeError('已有手动/固件控制会话，未开始实验')
        def compile_one(slot):
            dst=temp/f'worker-{slot}.o'
            subprocess.run([cc,'-isysroot',sdk,'-std=gnu11','-fblocks','-O2','-c',temp/'main.c','-o',dst],check=True)
        compile_one(0)
        reference_temp=reference['max_die_c']
        for pair,mode in ((1,'auto'),(1,'boost'),(2,'boost'),(2,'auto'),(3,'auto'),(3,'boost')):
            cool=time.monotonic()
            while True:
                pre=reading()
                if not auto(pre): raise RuntimeError('检测到外部或未复位的风扇控制，停止后续轮次')
                if pre['max_die_c']<=reference_temp+3 or time.monotonic()-cool>=45: break
                time.sleep(2)
            trial={'pair':pair,'mode':mode,'initial':pre,'cooldown_s':time.monotonic()-cool,
                   'loadavg_before':os.getloadavg(),'samples':[]}
            data['trials'].append(trial); save()
            print(f"Pair {pair}/3 {mode}: baseline {pre['max_die_c']} °C",flush=True)
            permit=None; keeper=None
            abort=threading.Event()
            try:
                if mode=='boost':
                    keeper=subprocess.Popen([helper,'keeper'],stdin=subprocess.PIPE,stdout=subprocess.DEVNULL)
                    print('等待系统管理员确认，确认后读取双扇最高目标，再开始 60 秒编译负载。',flush=True)
                    permit=subprocess.Popen(['/usr/bin/osascript','-e',script,shell,str(helper),pin,'boost','-1','0',
                                             str(SECONDS),str(keeper.pid)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
                    wait=time.monotonic()
                    while True:
                        if permit.poll() is not None:
                            stdout,stderr=permit.communicate()
                            raise RuntimeError('增强请求结束且未观察到目标：'+(stderr or stdout).strip())
                        sample=reading()
                        if confirmed(sample):
                            trial['confirmed_target']=sample
                            break
                        if time.monotonic()-wait>150: raise RuntimeError('等待管理员确认或确认硬件目标超时')
                        time.sleep(.15)
                start=time.monotonic()
                deadline=start+SECONDS
                def worker(slot):
                    times=[]
                    while not abort.is_set() and time.monotonic()<deadline:
                        t=time.monotonic(); compile_one(slot); end=time.monotonic()
                        if end<=deadline:times.append(end-t)
                    return times
                with concurrent.futures.ThreadPoolExecutor(max_workers=WORKERS) as executor:
                    jobs=[executor.submit(worker,i) for i in range(WORKERS)]
                    try:
                        while time.monotonic()<deadline:
                            if any(j.done() and j.exception() for j in jobs): raise RuntimeError('编译任务失败')
                            sample=reading();sample['t']=time.monotonic()-start
                            trial['samples'].append(sample)
                            if mode=='auto' and not auto(sample): raise RuntimeError('自动对照轮次出现外部风扇控制')
                            if mode=='boost' and not confirmed(sample) and sample['t']<58.5:
                                raise RuntimeError('硬件提前离开最高目标，结束该负载')
                            time.sleep(max(0,min(2,deadline-time.monotonic())))
                    finally:
                        abort.set()
                    durations=[duration for job in jobs for duration in job.result()]
                trial['compile_count']=len(durations)
                trial['objects_per_s']=len(durations)/SECONDS
                trial['compile_median_s']=statistics.median(durations)
                trials=trial['samples']
                trial['median_max_die_c']=statistics.median(s['max_die_c'] for s in trials)
                trial['peak_max_die_c']=max(s['max_die_c'] for s in trials)
                trial['mean_rpm']=[statistics.mean(s['fans'][i]['rpm'] for s in trials) for i in range(2)]
                trial['compiled_object_sha256']=hashlib.sha256((temp/'worker-0.o').read_bytes()).hexdigest()
            except BaseException as err:
                trial['failure']=str(err); save(); raise
            finally:
                if keeper:
                    keeper.stdin.close();keeper.wait(timeout=4)
                if permit:
                    try:
                        stdout,stderr=permit.communicate(timeout=8)
                        trial['control_receipt']=(stdout or stderr).strip()
                        trial['control_exit']=permit.returncode
                    except subprocess.TimeoutExpired:
                        permit.terminate(); permit.wait(timeout=4)
                        trial['control_receipt']='等待确认或还权超时'
                trial['final_auto_reads']=two_auto()
                save()
                if not all(auto(s) for s in trial['final_auto_reads']):
                    raise RuntimeError('系统自动模式尚未获得两次读回，停止后续试验')
            if mode=='boost' and trial.get('control_exit')!=0:
                raise RuntimeError('控制进程未返回成功，停止后续轮次')
            print(f"{mode} complete: {trial['compile_count']} objects, median max die {trial['median_max_die_c']:.1f} °C, recovery 0/0 verified",flush=True)
        data['finished']=datetime.datetime.now().astimezone().isoformat()
        save()

if __name__=='__main__':main()
