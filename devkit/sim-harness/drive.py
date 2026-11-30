"""启动验证 App 并按时间点截图。

用法: drive.py <模拟器 UDID> <输出目录> <名字> '<环境变量 JSON>' [t1 t2 ...]
不给时间点：启动 2 秒后截一张图（设置页）。
给了时间点：发 go 信号开始时间线，并在这些时刻（相对 go，单位秒）各截一张图。
App 的 NSLog 输出写到 <输出目录>/<名字>.log，里面每个事件后面带着岛当时的状态。
带判定的时间线（开头打 "IKH verdict pending"，目前是 fly）：结束后日志里必须有 "IKH verdict=PASS"，
否则（判定为 FAIL，或者时间线没跑到最后）本脚本以状态 1 退出。最后一个截图时刻要晚于时间线的最后一个探针。
"""
import json, os, subprocess, sys, time
udid, outdir, name, envjson = sys.argv[1:5]
shots = [float(x) for x in sys.argv[5:]]
os.makedirs(outdir, exist_ok=True)
env = dict(os.environ)
for k, v in json.loads(envjson).items():
    env['SIMCTL_CHILD_' + k] = str(v)
simset = os.environ.get('IK_SIM_SET')  # 可选：simctl --set 的设备目录，模拟器数据就不放在用户目录里
def sim(*a, **kw):
    pre = ['--set', simset] if simset else []
    return subprocess.run(['xcrun', 'simctl', *pre, *a], env=env, capture_output=True, text=True, **kw)
sim('terminate', udid, 'com.ikharness.app')
logpath = os.path.abspath(os.path.join(outdir, name + '.log'))
r = sim('launch', '--stdout=' + logpath, '--stderr=' + logpath, udid, 'com.ikharness.app')
print('launch:', r.stdout.strip(), r.stderr.strip())
time.sleep(2.0)
if not shots:
    sim('io', udid, 'screenshot', os.path.join(outdir, name + '.png'))
    sys.exit(0)
sim('spawn', udid, 'notifyutil', '-p', 'com.ikharness.go')
t0 = time.time()
for t in shots:
    d = t0 + t - time.time()
    if d > 0: time.sleep(d)
    a = time.time() - t0
    sim('io', udid, 'screenshot', os.path.join(outdir, '%s-%05.1f.png' % (name, t)))
    print('shot %.1f taken at %.2f..%.2f' % (t, a, time.time() - t0))
time.sleep(0.5)
sim('terminate', udid, 'com.ikharness.app')
try:
    log = open(logpath, encoding='utf-8', errors='replace').read()
except OSError:
    log = ''
if 'IKH verdict pending' in log:
    verdicts = [line[line.index('IKH verdict='):] for line in log.splitlines() if 'IKH verdict=' in line]
    if verdicts != ['IKH verdict=PASS']:
        print('FAILED:', verdicts[-1] if verdicts else 'the timeline did not reach its verdict')
        sys.exit(1)
    print('verdict: PASS')
