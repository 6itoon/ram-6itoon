import sys,struct,hashlib,subprocess,plistlib
f=open(sys.argv[1],'rb').read(); ca=sys.argv[2]; bundle=sys.argv[3] if len(sys.argv)>3 else None
magic,_,_,_,ncmds=struct.unpack('<5I',f[:20]); off=32; cs=None; le=None
for i in range(ncmds):
    c,s=struct.unpack('<2I',f[off:off+8])
    if c==0x1d: cs=struct.unpack('<2I',f[off+8:off+16])
    if c==0x19 and f[off+8:off+18]==b'__LINKEDIT': le=struct.unpack('<4Q',f[off+24:off+56])
    off+=s
print('filesize',len(f),'cs',cs,'end',cs[0]+cs[1],'linkedit fileoff+size',le[2]+le[3],'vmsize',le[1])
b=f[cs[0]:cs[0]+cs[1]]; m,l,n=struct.unpack('>3I',b[:12]); print('super',hex(m),l,n)
blobs={}
for i in range(n):
    t,o=struct.unpack('>2I',b[12+8*i:20+8*i]); mm,ll=struct.unpack('>2I',b[o:o+8]); blobs[t]=b[o:o+ll]; print(hex(t),hex(mm),ll)
for t in(0,0x1000):
    if t not in blobs: continue
    cd=blobs[t]; ver,fl,ho,io,ns,nc,cl=struct.unpack('>7I',cd[8:36]); hs,ht,pl,ps=cd[36:40]
    h=hashlib.sha1 if ht==1 else hashlib.sha256; page=1<<ps
    bad=[i for i in range(nc) if h(f[i*page:min((i+1)*page,cl)]).digest()[:hs]!=cd[ho+i*hs:ho+(i+1)*hs]]
    print('CD',hex(t),'ver',hex(ver),'flags',hex(fl),'hashtype',ht,'slots',nc,'codeLimit',cl,'bad pages',len(bad),'special',ns, 'ident',cd[io:cd.index(b'\0',io)])
    for s in range(1,ns+1):
        want=cd[ho-s*hs:ho-(s-1)*hs]; have=blobs.get(s)
        if s==1 and bundle: have=open(bundle+'/Info.plist','rb').read()
        if s==3 and bundle: have=open(bundle+'/_CodeSignature/CodeResources','rb').read()
        ok='zero' if want==b'\0'*hs else (h(have).digest()[:hs]==want if have else 'no blob')
        print('  special',s,ok)
cms=blobs[0x10000][8:]; open('/tmp/c.der','wb').write(cms); open('/tmp/cd.bin','wb').write(blobs[0])
print(subprocess.run(['openssl','cms','-verify','-inform','DER','-in','/tmp/c.der','-content','/tmp/cd.bin','-binary','-CAfile',ca,'-purpose','any','-out','/dev/null'],capture_output=True,text=True).stderr)
print(subprocess.run('openssl cms -cmsout -print -inform DER -in /tmp/c.der | grep -A3 "object:" | head -60',shell=True,capture_output=True,text=True).stdout)
for t in(0,0x1000):
    if t in blobs: print(hex(t),hashlib.sha1(blobs[t]).hexdigest(),hashlib.sha256(blobs[t]).hexdigest())
