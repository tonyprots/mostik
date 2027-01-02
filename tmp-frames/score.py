import json,sys
truth={t["file"]:t for t in json.load(open("tmp-frames/truth.json"))}
ok=miss=ghost=act=noact=badact=quiet=0
for l in open(sys.argv[1]):
    r=json.loads(l);t=truth[r["file"]]
    k=lambda x:x.lower().replace("ё","е")
    N={k(n) for n in t["names"]};got={k(n) for n in r["names"]+r["one_word"]}
    ok+=len(N&got);miss+=len(N-got);ghost+=len(got-N)
    a={k(n) for n in r["active"]};w={k(t["active"])} if t["active"] else set()
    act+=bool(w) and a==w;noact+=bool(w) and not a;badact+=bool(a-w);quiet+=not w and not a
    if got!=N or a!=w: print(r["file"],"share" if t["share"] else "", "missed",sorted(N-got),"extra",sorted(got-N),"active",sorted(a),"want",sorted(w))
print("names ok",ok,"missed",miss,"extra",ghost,"| active ok",act,"none",noact,"wrong",badact,"silent ok",quiet)
