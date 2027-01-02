# Временный стенд: системные дорожки из AMI (один и тот же человек на разных встречах), канал звонка.
import collections, glob, io, json, os, random, subprocess, sys
import numpy as np, pyarrow.parquet as pq, soundfile as sf
LEN = 600 * 16000
meet = collections.defaultdict(lambda: collections.defaultdict(list))
for f in sorted(glob.glob('data/*.parquet')):
    for b in pq.ParquetFile(f).iter_batches(64, columns=['meeting_id', 'speaker_id', 'begin_time', 'end_time', 'audio']):
        for r in b.to_pylist():
            if r['begin_time'] > 1500: continue
            meet[r['meeting_id']][r['speaker_id']].append((r['begin_time'], r['end_time'], r['audio']['bytes']))
groups = collections.defaultdict(list)
for m, s in meet.items():
    if len(s) >= 3: groups[m[:-1]].append(m)
rnd = random.Random(5); os.makedirs('tracks', exist_ok=True); n = 0
OP = ['-c:a', 'libopus', '-application', 'voip', '-frame_duration', '20']
def ff(x, *a): return subprocess.run(['ffmpeg', '-v', 'error', '-f', 's16le', '-ar', '16000', '-ac', '1', '-i', '-', *a, '-'], input=x, capture_output=True, check=True).stdout
def dec(o): return subprocess.run(['ffmpeg', '-v', 'error', '-i', '-', '-ar', '16000', '-ac', '1', '-f', 's16le', '-'], input=o, capture_output=True, check=True).stdout
for g, ms in sorted(groups.items()):
    if len(ms) < 2: continue
    for k, m in enumerate(sorted(ms)[:4]):
        who = sorted(meet[m]); rnd.shuffle(who); who = who[:1 + (n % 3)]
        t0 = min(t[0][0] for t in (sorted(meet[m][w]) for w in who)); x = np.zeros(LEN, np.float32); ref = []
        for w in who:
            for a, b, raw in meet[m][w]:
                i = int((a - t0) * 16000)
                if i < 0 or i >= LEN: continue
                y = sf.read(io.BytesIO(raw), dtype='float32')[0][:LEN - i] * 32767; x[i:i + len(y)] += y; ref.append([a - t0, a - t0 + len(y) / 16000, w])
        cond = ('opus', 'noisy', 'opus', 'noisy')[(k + n // 4) % 4]
        p = np.clip(x, -32768, 32767)
        if cond == 'noisy':
            q = np.random.default_rng(n); z = np.fft.irfft(np.fft.rfft(q.standard_normal(LEN)) / np.maximum(1, np.arange(LEN // 2 + 1)) ** .5, LEN)
            act = p[np.abs(p) > 50]; z *= np.sqrt((act ** 2).mean() / (z ** 2).mean()) * 10 ** (-q.uniform(10, 17) / 20); p = np.clip(p + z, -32768, 32767)
            o = ff(p.astype('<i2').tobytes(), '-af', 'afftdn=nr=15:tn=1,acompressor=threshold=-26dB:ratio=3', *OP, '-b:a', '12k', '-f', 'ogg')
        else: o = ff(p.astype('<i2').tobytes(), *OP, '-b:a', '16k', '-f', 'ogg')
        sf.write(f'tracks/{m}_{cond}.wav', np.frombuffer(dec(o), '<i2'), 16000); json.dump(ref, open(f'tracks/{m}_{cond}.json', 'w')); n += 1
print(n, 'tracks')
