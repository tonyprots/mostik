import base64, glob, json, os, subprocess, sys, time
from pathlib import Path
import numpy as np
sys.path.insert(0, 'engine/vendor_transcriber')
from audio_transcription.audio import add_noise_floor
from audio_transcription.diarization_worker import write_embeddings
shard, total = map(int, sys.argv[1:3]); b64 = lambda v: base64.b64encode(np.asarray(v, '<f2').tobytes()).decode()
for p in sorted(glob.glob('tracks/*.wav'))[shard::total]:
    t = time.time(); name = Path(p).stem; src = add_noise_floor(Path(p), Path('/tmp/in.wav'))
    try: subprocess.run(['bin/cli', 'process', str(src), '--mode', 'offline', '--threshold', '0.7', '--output', '/tmp/o.json', '--export-embeddings', '/tmp/e.json', '--compute-units', 'cpu-only'], check=True, capture_output=True, timeout=900)
    except Exception as e: print('FAIL', name, type(e).__name__, flush=True); continue
    write_embeddings(Path('/tmp/w.json'), json.load(open('/tmp/o.json')), Path('/tmp/e.json'), .7)
    d = json.load(open('/tmp/w.json')); ref = json.load(open(p[:-4] + '.json'))
    for s, c in d['centroids'].items():
        seg = [x for x in d['segments'] if x['speaker'] == s]; sec = sum(x['end'] - x['start'] for x in seg); who = {}
        for x in seg:
            for a, b, w in ref:
                o = min(b, x['end']) - max(a, x['start'])
                if o > 0: who[w] = round(who.get(w, 0) + o, 1)
        win = [w for w in d['windows'] if w['speaker'] == s]; step = max(1, len(win) // 10)
        print('ROW', json.dumps({'t': name, 's': s, 'sec': round(sec, 1), 'who': who, 'nw': len(win), 'c': b64(c), 'w': [[round(w['end'] - w['start'], 1), b64(w['vector'])] for w in win[::step][:10]]}), flush=True)
    print('SEG', json.dumps({'t': name, 'seg': [[round(x['start'], 2), round(x['end'], 2), x['speaker']] for x in d['segments']]}), flush=True)
    print('DONE', name, round(time.time() - t), flush=True)
