"""Offline target agreement only. P02 is setup. P06 and P24 are held out.
First task: pre-click fixations. Last task: central second of independent targets.
The three alignments differ only in timestamp assumptions, never in thresholds.
"""
import csv,json,sys,math,subprocess,pathlib,collections,itertools,statistics as st,tempfile
root=pathlib.Path('.build/posture25')
def read(file):return [json.loads(r) for r in file.read_text().splitlines()]
def stamp(r):return float(r['id'].split('@')[-1])
def suggest(row,old):
    # No output recovery. Only move when alternative eye fit and both
    # model variants all support the same direction on the relevant axis.
    if old is None:return
    v=[row[m] for m in ['eye','fixed','model']]
    if None in v:return old
    q=list(old)
    for j,scale in enumerate((1.6,1)):
        d=[(a[j]-old[j])*scale for a in v]
        if (min(d)>.05 or max(d)<-.05) and max(d)-min(d)<.08:
            q[j]+=st.median(d)*.5/scale
    return q
def run(pid,mode):
    d=root/('P_'+pid)
    logs=read(d/'events.jsonl')
    start,stop,final,end=[r['epoch'] for r in logs if r.get('type','').startswith('recording')]
    clicks=[r for r in logs if r.get('type')=='mouseclick' and start<=r['epoch']<=stop]
    assert len(clicks)==9
    width=st.median(r['windowInnerWidth'] for r in clicks)
    height=width/1.6
    y0=st.median(r['screenY']-r['clientY'] for r in clicks)
    first,last=read(d/'first.jsonl'),read(d/'last.jsonl')
    for task,frames in [('first',first),('last',last)]:
        pts=subprocess.check_output(['ffprobe','-v','error','-select_streams','v:0','-show_entries','packet=pts_time','-of','csv=p=0',d/(task+'.webm')])
        # Duplicate webcam timestamps are serialized a millisecond apart on conversion.
        pts=[float(t) for t in pts.split()]
        assert len(pts)==len(frames) and max(abs(stamp(r)-t) for r,t in zip(frames,pts))<.005
    labels=[]
    for r in clicks:
        t=(r['epoch']-start)/1000
        labels.append(dict(start=t-1.65,end=t-.05,x=r['screenX']/width,y=r['screenY']/height))
    a=list(csv.DictReader((d/'targets.tsv').open(),delimiter='\t'))
    groups=[(k,list(g)) for k,g in itertools.groupby(a,lambda r:(int(r['Dot_X']),int(r['Dot_Y'])))]
    assert len(groups)==9
    off=(stop-start)/1000-stamp(first[-1])
    gap=(float(a[-1]['Epoch'])-final)/1000-stamp(last[-1])
    assert abs(off)<1 and abs(gap)<1
    # Spread clocks over the recording, or anchor at start/end.
    for arr,extra,base in [(first,off,0),(last,gap,60)]:
        dur=stamp(arr[-1])
        for f in arr:
            t=stamp(f)
            f['id']='frame@'+str(base+t+extra*{'start':0,'end':1,'linear':t/dur}[mode])
            f.pop('texture',None)
    for (x,y),g in groups:
        a0=(float(g[0]['Epoch'])-final)/1000
        a1=(float(g[-1]['Epoch'])-final)/1000
        assert 2.8<a1-a0<3.1
        mid=60+(a0+a1)/2
        labels.append(dict(start=mid-1,end=mid+.60,x=x/width,y=(y+y0)/height))
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        f=pathlib.Path(tmp)/'frames'
        l=pathlib.Path(tmp)/'labels'
        f.write_text(''.join(json.dumps(r)+'\n' for r in first+last))
        l.write_text(json.dumps(labels))
        table=subprocess.check_output(['.build/posture23/replay','score',f,l],text=True)
    targets={k['start']:(k['x'],k['y']) for k in labels[9:]}
    a=collections.defaultdict(dict)
    pitches={}
    for r in csv.DictReader(table.splitlines()):
        key=(float(r['target']),float(r['time']))
        a[key][r['method']]=(float(r['x']),float(r['y'])) if int(r['show']) else None
        pitches[key]=float(r['pitchChange'])
    assert set(k[0] for k in a)==set(targets)
    if any('noFit' in r for r in a.values()):
        print(pid,mode,'noFit',len(a),sep=',');return
    def distance(p,q):
        return math.hypot((p[0]-q[0])*1.6,p[1]-q[1]) if p and q else math.inf
    for meth in ('map213','guarded','trial'):
        errors=[];lost=gain=hits=jumps=changed=both=transitions=0
        prev=None;lasttarget=None;side=0
        for (k,t),r in a.items():
            old=r['map213']
            p=suggest(r,old) if meth=='trial' else r[meth]
            err=distance(p,targets[k])
            e0=distance(old,targets[k])
            if p:
                errors.append(err)
                hits+=err<.046
                changed+=distance(p,old)>1e-8
                if prev and k==lasttarget:
                    jumps+=distance(prev,p)>.1
                    transitions+=1
            lost+=e0<.046<=err
            gain+=err<.046<=e0
            if old and err>=.046 and all(distance(r[m],targets[k])>=.046 and r[m] for m in ['eye','fixed','model']):
                both+=1
                est=[old]+[r[m] for m in ['eye','fixed','model']]
                side+=any(all(sign*(pt[j]-targets[k][j])*(1.6 if j==0 else 1)>.046 for pt in est)
                          for sign in [-1,1] for j in [0,1])
            prev=p;lasttarget=k
        print(pid,mode,meth,len(a),len(errors),round(st.mean(errors)*100,2) if errors else '-',hits,lost,gain,jumps,transitions,changed,both,
              sum(abs(p)>=4.99 for p in pitches.values()),side,sep=',')
print('participant,clock,method,frames,shown,meanDistancePctHeight,hits,lost,gained,jumps,adjacent,changed,allMiss,tilt5,sameSide')
for pid in sys.argv[1:]:
    for mode in ['linear','start','end']:run(pid,mode)
