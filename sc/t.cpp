#include "CSigner.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>
using namespace std;
static string rd(const char*p){ifstream f(p,ios::binary);return string(istreambuf_iterator<char>(f),{});}
int main(int c,char**v){
  string cmd=v[1]; CSBuffer b,k;
  if(cmd=="req"){ if(!cs_new_request(&b,&k))return 1; ofstream("req.pem").write((char*)b.data,b.length); ofstream("key.pem").write((char*)k.data,k.length); return 0;}
  if(cmd=="p12"){ string ce=rd(v[2]),ke=rd("key.pem"); if(!cs_make_p12((const uint8_t*)ce.data(),ce.size(),(const uint8_t*)ke.data(),ke.size(),"pw",&b))return 1; ofstream("id.p12",ios::binary).write((char*)b.data,b.length); return 0;}
  if(cmd=="info"){ string p=rd(v[2]); char s[128],n[256]; int64_t e; bool ok=cs_p12_info((const uint8_t*)p.data(),p.size(),v[3],s,128,n,256,&e); printf("%d %s %s %lld\n",ok,ok?s:"",ok?n:"",ok?(long long)e:0LL); return 0;}
  if(cmd=="read"){ bool ok=cs_read_app_file(v[2],v[3],&b); printf("%d %zu\n",ok,ok?b.length:0); return 0;}
  if(cmd=="x"){ return !cs_extract(v[2],v[3]);}
  if(cmd=="z"){ return !cs_archive(v[2],v[3],1);}
  if(cmd=="ent"){ bool ok=cs_entitlements(v[2],&b); if(ok) fwrite(b.data,1,b.length,stdout); else puts("none"); return 0;}
  if(cmd=="sign"){ char*e=cs_sign(v[2],"id.p12",getenv("PW")?getenv("PW"):"pw",(const char*const*)v+3,c-3); puts(e?e:"signed"); return e!=0;}
}
