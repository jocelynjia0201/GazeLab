"""Read complete, CRC-verified images only, from Zenodo 6045494 initial ZIP ranges."""
import sys,struct,zlib,re,pathlib,hashlib
root=pathlib.Path('.build/posture23')
people=[int(a) for a in sys.argv[1:]]
required=[0,1,2,3,4,5,6,10,11,12]
hashes={
    1:'574ba9c6c419210063177c0015bd0fd01ac69d60a3915cd965da5688276e858a',
    2:'a89a21c0be0ef7387d2d1221921471b15d8e56c0e5d29b55fc73e394cfb5643c',
    8:'1f77f2fa6666400940a9738c6d8c158fb536516fe668da27c4cdf27c098c5ff1',
}
def unpack(p,folder):
    folder.mkdir(exist_ok=True)
    seen={}
    archive=root/f'P{p}.zip'
    if not archive.is_file():archive=root/f'P{p}.part'
    with open(archive,'rb') as f:
        while len(h:=f.read(30))==30 and h[:4]==b'PK\x03\x04':
            _,_,flags,method,_,_,crc,packed,size,n,m=struct.unpack('<4s5H3I2H',h)
            if flags&9 or packed>15_000_000 or size>20_000_000: raise ValueError('unsupported format')
            name=f.read(n).decode()
            f.read(m)
            if '/T2/' in name: break
            body=f.read(packed)
            if len(body)<packed: break
            match=re.fullmatch(rf'P{p}/T1/({p}_(\d+)_(\d+)\.png)',name)
            if not match or int(match[2]) not in required: continue
            if method==8: body=zlib.decompress(body,-15)
            if len(body)!=size or zlib.crc32(body)!=crc or not body.startswith(b'\x89PNG'): raise ValueError(name)
            image=folder/match[1]
            image.write_bytes(body)
            seen.setdefault(int(match[2]),set()).add(int(match[3]))
    poses=[k for k in sorted(seen) if seen[k]==set(range(21))]
    if poses!=required:raise ValueError(f'incomplete pose groups: {poses}')
for p in people:
    if p not in hashes: raise ValueError('unknown source')
    folder=root/('photos%d'%p)
    paths=[str(folder/f'{p}_{k}_{j}.png') for k in required for j in range(21)]
    if not all(pathlib.Path(name).is_file() for name in paths):
        unpack(p,folder)
    digest=hashlib.sha256()
    for path in paths:
        digest.update(hashlib.sha256(pathlib.Path(path).read_bytes()).digest())
    if digest.hexdigest()!=hashes[p]: raise ValueError('different photo set')
    print('verified',p,len(paths))
    (root/f'list{p}.txt').write_text('\n'.join(paths)+'\n')
