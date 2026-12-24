"""Adapter for already licensed, zero-based, 30 Hz EYEDIAP DS pairs.
No download, login, network, resampling of missing annotations or camera access.
Needs rows from the offline extractor and explicit verified screen dimensions.
"""
import argparse, collections, json, math, pathlib, tempfile

def load_track(path, w, h):
    data={}
    with path.open() as f:
        header=next(f)
        if header.split(';')[0].strip().isdigit():
            raise ValueError('expected a header before the frame numbers')
        for line in f:
            if not line.strip():continue
            a=line.split(';')
            n,x,y=int(a[0]),float(a[1]),float(a[2])
            if n in data or n<0:raise ValueError('duplicate or negative frame')
            data[n]=(x/w,y/h) if 0<=x<=w and 0<=y<=h else None
    return data

def read_session(folder,w,h):
    track=load_track(folder/'screen_coordinates.txt',w,h)
    segments=[]
    frames=[]
    with (folder/'features.jsonl').open() as f:
        for n,s in enumerate(f):
            row=json.loads(s)
            idx,ts=row['id'].split('@')
            if int(idx)!=n or abs(float(ts)-n/30)>0.5/30:
                raise ValueError('input must start at frame zero and be aligned at 30 Hz')
            frames.append(row)
            p=track.get(n)
            if p is None:continue
            if segments and n==segments[-1][1] and segments[-1][2]==p:
                segments[-1][1]+=1
            else:segments.append([n,n+1,p])
    if not frames or 0 not in track or max(track)>=len(frames):
        raise ValueError('check frame origin and length')
    # Each discrete target must be unchanged for at least 0.9 seconds.
    return frames,[t for t in segments if t[1]-t[0]>=27]

def prepare(static,moving,w,h):
    if not w>0 or not h>0 or not math.isfinite(w+h): raise ValueError('bad resolution')
    pid,condition,task,state=static.name.split('_')
    if (task,state)!=('DS','S') or moving.name!=f'{pid}_{condition}_DS_M':
        raise ValueError('need matched static and moving DS sessions')
    first,starts=read_session(static,w,h)
    second,tests=read_session(moving,w,h)
    if len(starts)<9 or not tests:raise ValueError('insufficient stable targets')
    # Select nine spatially separated controls from the STATIC file only.
    calibration=[]
    for y in (.1,.5,.9):
        for x in (.1,.5,.9):
            a=min(starts,key=lambda t: (x-t[2][0])**2+(y-t[2][1])**2)
            if math.dist((x,y),a[2])>.25:raise ValueError('poor grid coverage')
            calibration.append(a)
            starts=[t for t in starts if math.dist(a[2],t[2])>.08]
    output=[];labels=[]
    def push(items):
        for row in items:
            j=len(output)
            output.append(dict(row,id=f'{j}@{j/30}'))
    for start,end,(x,y) in sorted(calibration):
        begin=len(output)
        push(first[start:end])
        labels.append(dict(start=begin/30,end=len(output)/30,x=x,y=y))
    # New stream. Preserve every moving-session frame including blinks.
    shift=len(output)
    push(second)
    for start,end,(x,y) in tests:
        labels.append(dict(start=(start+shift)/30,end=(end+shift)/30,x=x,y=y))
    return output,labels

def test():
    with tempfile.TemporaryDirectory() as d:
        a,b=[pathlib.Path(d)/('1_A_DS_'+s) for s in 'SM']
        for path,n in [(a,9),(b,2)]:
            path.mkdir()
            with (path/'screen_coordinates.txt').open('w') as f,(path/'features.jsonl').open('w') as g:
                print('frame;x;y;X;Y;Z',file=f)
                for i in range(n*33):
                    j=i//33
                    x,y=(10+40*(j%3),10+40*(j//3)) if path==a else (20+60*j,75)
                    print(f'{i};{x};{y};0;0;0',file=f)
                    print(json.dumps(dict(id=f'{i}@{i/30}',source=path.name)),file=g)
        rows,labels=prepare(a,b,100,100)
        assert len(rows)==363 and len(labels)==11 and labels[9]['start']==9.9
        assert labels[9]['x']==.2 and labels[-1]['y']==.75
        assert all(r['source']==a.name for r in rows[:297])
        assert all(r['source']==b.name for r in rows[297:])
        try:prepare(b,a,100,100)
        except ValueError:pass
        else:raise AssertionError('train/test swap')
        with (b/'screen_coordinates.txt').open('a') as f: print('0;1;2;',file=f)
        try:prepare(a,b,100,100)
        except ValueError:pass
        else:raise AssertionError('repeated label')
        print('PASS synthetic DS session separation, timing, coordinates and rejection')

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--test',action='store_true')
    parser.add_argument('--pair',nargs=2,type=pathlib.Path)
    parser.add_argument('--size',nargs=2,type=float)
    parser.add_argument('--out',type=pathlib.Path)
    args=parser.parse_args()
    if args.test:test()
    elif args.pair and args.size and args.out:
        rows,labels=prepare(*args.pair,*args.size)
        args.out.mkdir(mode=0o700,exist_ok=False)
        with (args.out/'paired.jsonl').open('x') as f:
            for row in rows: print(json.dumps(row),file=f)
        with (args.out/'intervals.json').open('x') as f:json.dump(labels,f)
    else:parser.error('provide pair, size and output or --test')
