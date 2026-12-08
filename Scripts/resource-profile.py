#!/usr/bin/env python3
"""Sample XTools and its helpers together on macOS; compare equivalent measurement conditions."""
import argparse
import datetime
import json
import math
import os
from pathlib import Path
import plistlib
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
MIB = 1024 ** 2


def snapshot(binary, bundle, components):
    raw = subprocess.check_output([binary, bundle, *components])
    return json.loads(raw)


def capture(binary, opts):
    samples = []
    per_role = {}
    prev = snapshot(binary, opts.bundle, opts.include_executable)
    start = time.monotonic()
    last_time = start
    for i in range(1, opts.seconds + 1):
        time.sleep(max(0, start + i - time.monotonic()))
        current = snapshot(binary, opts.bundle, opts.include_executable)
        now = time.monotonic()
        old = {(p['pid'], p['start']): p['cpu_seconds'] for p in prev['processes']}
        if not any(x['name']=='XTools' for x in current['processes']):
            raise RuntimeError('采样期间主进程退出，停止本次比较')
        elapsed_cpu = 0
        footprints = {}
        for proc in current['processes']:
            key = (proc['pid'], proc['start'])
            # A new process's CPU since birth falls inside this interval.
            delta = max(0, proc['cpu_seconds'] - old.get(key, 0))
            elapsed_cpu += delta
            role = per_role.setdefault(proc['name'], {'cpu_seconds': 0, 'peak_mib': 0})
            role['cpu_seconds'] += delta
            footprints[proc['name']] = footprints.get(proc['name'],0) + proc['footprint']/MIB
        for name,mib in footprints.items():
            per_role[name]['peak_mib'] = max(per_role[name]['peak_mib'],mib)
        samples.append({
            'cpu': 100 * elapsed_cpu / (now-last_time),
            'mib': sum(p['footprint'] for p in current['processes'])/MIB,
            'processes': sorted(p['name'] for p in current['processes']),
            'visible_windows': current['visible_windows'], 'host_active': current['host_active']
        })
        prev, last_time = current, now
    elapsed = last_time-start
    return {
        'elapsed_s': elapsed,
        'cpu_pct': sum(r['cpu_seconds'] for r in per_role.values())*100/elapsed,
        'peak_cpu_pct': max(s['cpu'] for s in samples), 'median_mib': statistics.median(s['mib'] for s in samples),
        'peak_mib': max(s['mib'] for s in samples), 'roles': per_role, 'samples':samples
    }


def summarize(rounds):
    def field(key):
        values = sorted(r[key] for r in rounds)
        return {'p50':statistics.median(values), 'p95':values[math.ceil(.95*len(values))-1], 'max':values[-1]}
    return {'cpu_pct':field('cpu_pct'), 'median_mib':field('median_mib'), 'peak_mib':field('peak_mib')}


def compare(report, baseline):
    for key in ('scenario','model','macos','seconds','round_count','component_names'):
        if report[key] != baseline[key]: raise ValueError(f'测量条件不一致：{key}')
    if not report.get('comparison_eligible',True) or not baseline.get('comparison_eligible',True):
        raise ValueError('采样期间没有维持指定的场景，不能用作回归比较')
    if report['observed_states'] != baseline['observed_states']:
        raise ValueError('窗口可见性、前台状态或存活的辅助进程组合不一致')
    before, after = baseline['summary'], report['summary']
    cpu_change = after['cpu_pct']['p50'] - before['cpu_pct']['p50']
    memory_change = after['median_mib']['p50'] / max(.001,before['median_mib']['p50']) - 1
    return {'cpu_change_pp':cpu_change, 'memory_change_fraction':memory_change,
            'review_before_release':cpu_change > .5 or memory_change > .2}


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--scenario', required=True, help='场景标签，如 idle-closed / gesture-preview / full-scan / fan-visible')
    p.add_argument('--bundle',type=Path,default=Path.home()/'Applications/XTools.app')
    p.add_argument('--include-executable',type=Path,action='append',default=[], help='同时统计一个受控的场景工具')
    p.add_argument('--rounds',type=int,default=5)
    p.add_argument('--seconds',type=int,default=60,help='每轮时长（秒）')
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--baseline',type=Path)
    a=p.parse_args()
    if a.rounds < 1 or a.seconds < 1: p.error('采样轮数、时长必须为正整数')
    a.bundle=a.bundle.resolve()
    a.include_executable=[x.resolve() for x in a.include_executable]
    version=plistlib.loads((a.bundle/'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
    info=lambda *args: subprocess.check_output(args,text=True).strip()
    with tempfile.TemporaryDirectory(prefix='xtools-metrics-') as td:
        binary=Path(td)/'sample'
        subprocess.run(['xcrun','clang','-O2','-fobjc-arc','-Wall','-Wextra','-Werror',str(ROOT/'Scripts/resource-snapshot.m'),'-framework','AppKit','-o',binary],check=True)
        if not any(x['name']=='XTools' for x in snapshot(binary,a.bundle,a.include_executable)['processes']):
            p.error('指定的 XTools 应用当前未运行')
        report={'date':datetime.datetime.now().astimezone().isoformat(),'model':info('sysctl','-n','hw.model'),
                'macos':info('sw_vers','-productVersion'),'version':version,
                'scenario':a.scenario,'seconds':a.seconds,'round_count':a.rounds,
                'component_names':sorted(x.name for x in a.include_executable),'rounds':[]}
        for n in range(a.rounds):
            result=capture(binary,a)
            report['rounds'].append(result)
            print(f"{a.scenario} {n+1}/{a.rounds}: CPU {result['cpu_pct']:.3f}% · footprint {result['median_mib']:.1f} MiB", flush=True)
    report['summary']=summarize(report['rounds'])
    states={ (tuple(s['processes']),s['visible_windows'],s['host_active']) for r in report['rounds'] for s in r['samples']}
    report['observed_states']=[[list(ps),win,act] for ps,win,act in sorted(states)]
    report['comparison_eligible'] = a.scenario!='idle-closed' or all(win==0 and not active for _,win,active in states)
    if not report['comparison_eligible']:
        print('存在可见窗口或前台活动，本次是混合记录，不能作为闭窗基线。')
    if a.baseline: report['comparison']=compare(report,json.loads(a.baseline.read_text()))
    a.output.parent.mkdir(parents=True,exist_ok=True)
    a.output.write_text(json.dumps(report,ensure_ascii=False,indent=2))
    print(json.dumps(report['summary'],ensure_ascii=False))
    if report.get('comparison',{}).get('review_before_release'): sys.exit(2)


if __name__=='__main__': main()
