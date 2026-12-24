"""Aggregate only. No photo paths, individual gaze series, or features in output."""
import csv,sys,statistics as st,math,collections as co
def read(file,key):
    rows=co.defaultdict(dict)
    for r in csv.DictReader(open(file,encoding='utf-8')):
        k=tuple(r[i] for i in key)
        assert r['method'] not in rows[k]
        rows[k][r['method']]=r
    return rows
def mean(xs): return f'{st.mean(xs):.4f}' if xs else 'NA'
def report(title,a,methods,photo):
    # hit = abs. error < half a row spacing on photos, <1.5% height on clip.
    ref='map213'
    for method in methods:
        values=[];shared=[];old=[];gained=lost=lost_show=added=hits=passes=paired=0
        for row in a:
            def error(m):
                r=row[m]
                if photo:
                    return abs(float(r['prediction'])-int(r['target'])//7)
                return float(r['absoluteY']) if int(r['show']) else math.nan
            e=error(method);e0=error(ref)
            limit=.5 if photo else .015
            if math.isfinite(e): values.append(e)
            if math.isfinite(e0) and math.isfinite(e):
                old.append(e0); shared.append(e)
                gained+=e<limit<=e0
                lost+=e0<limit<=e
            elif math.isfinite(e0): lost_show+=1
            elif math.isfinite(e): added+=1
            hits+=e<limit
            if photo and int(float(row['inRange']['prediction'])):
                passes+=1
                paired+=e<limit
        print(title,method,len(a),len(values),hits,mean(values),gained,lost,lost_show,added,len(shared),mean(old),mean(shared),passes if photo else '-',paired if photo else '-',sep=',')
def summarize(photos,clip):
    groups=read(photos,['person','pose','target'])
    by=co.defaultdict(list)
    for (person,hp,t),row in groups.items():
        assert set(row)>={'eye','model','fixed','texture','blend','map213','inRange'}
        h=int(hp)
        if h==0: by['same'].append(row); continue
        if h not in {1,2,3,4,5,6,10,11,12}:continue
        by['all'].append(row)
        by['P'+person].append(row)
        if h>=5:
            by['fine'].append(row)
            by['fineP'+person].append(row)
        if row['inRange']['prediction']=='0.0':by['outside'].append(row)
        if h in [4,6]:by['lower'].append(row)
        if abs(float(row['eye']['pitchChange']))>=4.99:by['pitch5'].append(row)
    print('group,method,n,estimated,hit,meanError,fixed,spoiled,lostOutput,extraOutput,common,oldOnCommon,newOnCommon,inRange,hitAndInRange')
    for label,rows in by.items():
        methods=['map213','eye','texture','fixed','model','blend','agree']
        if label.startswith('fine'):methods=['blend','still13','varied13']
        report(label,rows,methods,True)
    video=read(clip,['time'])
    for label in ['all']+sorted({v['map213']['target'] for v in video.values()}):
        report('video'+label,[r for r in video.values() if label=='all' or r['map213']['target']==label],['map213','eye','texture','fixed','model','blend','guarded'],False)
if __name__=='__main__':summarize(*sys.argv[1:])
