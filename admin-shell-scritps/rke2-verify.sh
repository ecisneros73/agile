#!/usr/bin/env bash
# Bash entry point; Python standard library handles SSH concurrency and TCP/UDP echo.
set -euo pipefail
command -v python3 >/dev/null || { echo 'Install approved Python 3 on the admin host first.' >&2; exit 2; }
exec python3 - "$@" <<'PY'
import argparse,csv,concurrent.futures as cf,ipaddress,json,os,re,secrets,shlex,subprocess,sys,time
from pathlib import Path 
p=argparse.ArgumentParser(description='RKE2 Canal/VXLAN preflight; no installation or configuration changes.')
p.add_argument('--stack',required=True);p.add_argument('--region',required=True);p.add_argument('--profile');p.add_argument('--user',required=True);p.add_argument('--key');p.add_argument('--active',action='store_true',help='Authorize temporary TCP/UDP listeners on private node IPs');p.add_argument('--endpoint',action='append',default=[],help='Approved HTTPS URL, repeat for package/artifact/registry endpoints');p.add_argument('--offline',action='store_true',help='Air-gap; artifact availability requires separate review');p.add_argument('--rke2-endpoint',help='HA DNS hostname only');p.add_argument('--rancher-endpoint',help='HA DNS hostname only');p.add_argument('--es-role',choices=['agent','external'],default='agent');p.add_argument('--report',default='rke2-preflight.csv');a=p.parse_args()
if not re.fullmatch(r'[A-Za-z0-9_.-]+',a.user) or a.user.startswith('-'):p.error('Invalid SSH user')
if a.offline and a.endpoint:p.error('Choose --offline or --endpoint')
if not a.offline and not a.endpoint:p.error('Supply approved --endpoint URL(s), or --offline')
for url in a.endpoint:
 if not url.startswith('https://'):p.error('Endpoints must use HTTPS')
for host in (a.rke2_endpoint,a.rancher_endpoint):
 if host and not re.fullmatch(r'[A-Za-z0-9.-]+',host):p.error('HA endpoints must be hostnames or IPv4 addresses without scheme or port')
aws=['aws','--region',a.region,'--output','json']+(['--profile',a.profile] if a.profile else [])
def aw(*args):return json.loads(subprocess.check_output(aws+list(args),text=True))
try:
 stack=aw('cloudformation','describe-stacks','--stack-name',a.stack)['Stacks'][0]
 items=aw('cloudformation','list-stack-resources','--stack-name',a.stack)['StackResourceSummaries']
 ids=[x['PhysicalResourceId'] for x in items if x['ResourceType']=='AWS::EC2::Instance' and x.get('PhysicalResourceId')]
 if not ids:raise ValueError('No EC2 resources in stack')
 instances=[x for r in aw('ec2','describe-instances','--instance-ids',*ids)['Reservations'] for x in r['Instances']]
 health={x['InstanceId']:x for x in aw('ec2','describe-instance-status','--include-all-instances','--instance-ids',*ids)['InstanceStatuses']}
except Exception as e:sys.exit('AWS discovery failed: '+str(e))
rows=[]
def record(node,check,status,detail=''):
 rows.append([node,check,status,str(detail)])
expected={**{'p-up-rke2-'+str(i):('workload','agent','m8i.8xlarge') for i in range(12)},**{'p-up-cp-'+str(i):('workload','server','c7i.2xlarge') for i in range(3)},**{'p-up-es-'+str(i):('workload' if a.es_role=='agent' else 'external',a.es_role,'i3en.2xlarge') for i in range(4)},**{'p-up-rancher-'+str(i):('rancher','server','c7i.2xlarge') for i in range(3)}}
nodes={}
record('STACK','CloudFormation state','PASS' if stack['StackStatus'] in ('CREATE_COMPLETE','UPDATE_COMPLETE','IMPORT_COMPLETE') else 'FAIL',stack['StackStatus'])
for x in instances:
 name=next((t['Value'] for t in x.get('Tags',[]) if t['Key']=='Name'),'')
 if name not in expected or name in nodes:record(name or x['InstanceId'],'Inventory','FAIL','Unexpected or duplicate name');continue
 group,role,typ=expected[name];ip=x.get('PrivateIpAddress','');h=health.get(x['InstanceId'],{})
 ok=x['State']['Name']=='running' and x['InstanceType']==typ and bool(ip) and h.get('SystemStatus',{}).get('Status')=='ok' and h.get('InstanceStatus',{}).get('Status')=='ok'
 record(name,'EC2 running/type/system/instance checks','PASS' if ok else 'FAIL',f'{ip} {x["InstanceType"]} {x["State"]["Name"]} {h.get("SystemStatus",{}).get("Status")}/{h.get("InstanceStatus",{}).get("Status")}')
 if ip and x['State']['Name']=='running':nodes[name]={'ip':str(ipaddress.IPv4Address(ip)),'group':group,'role':role}
for n in expected.keys()-nodes.keys():record(n,'Inventory','FAIL','Missing or not running')
outputs={o['OutputKey']:o['OutputValue'] for o in stack.get('Outputs',[])}
efs=[]
for label,key in [('Pipeline','PipelineEfsFileSystemId'),('Utility','UtilityEfsFileSystemId')]:
 fid=outputs.get(key) or (outputs.get('EfsFileSystemId') if label=='Pipeline' else None)
 try:
  if not fid:raise ValueError('Missing output')
  targets=aw('efs','describe-mount-targets','--file-system-id',fid)['MountTargets'];ips=[t['IpAddress'] for t in targets if t['LifeCycleState']=='available']
  record('STACK',label+' EFS targets','PASS' if len(ips)>=2 else 'FAIL',str(ips));efs.extend((label,ip) for ip in ips)
 except Exception as e:record('STACK',label+' EFS discovery','FAIL',e)
bucket=outputs.get('PipelineBucketName')
if not bucket:record('STACK','Pipeline bucket output','FAIL','Missing')
ssh=['ssh','-o','BatchMode=yes','-o','ConnectTimeout=8','-o','StrictHostKeyChecking=yes','-o','ServerAliveInterval=15','-o','ServerAliveCountMax=2']+(['-i',a.key] if a.key else [])
def cmd(n,code,*args):return ssh+[a.user+'@'+nodes[n]['ip'],'python3 -c '+shlex.quote(code)+' '+ ' '.join(shlex.quote(str(s)) for s in args)]
LOCAL=r'''
import json,os,platform,shutil,subprocess,sys,socket,re
from urllib.parse import urlsplit
cfg=json.loads(sys.argv[1]); out=[]
def emit(c,s,d=''):out.append([c,s,str(d)])
def run(*c):
 try:
  r=subprocess.run(c,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,universal_newlines=True,timeout=20);return r.returncode,r.stdout.strip()
 except Exception as e:return 255,str(e)
def check(c,ok,d=''):emit(c,'PASS' if ok else 'FAIL',d)
def active(unit):return run('systemctl','is-active',unit)[0]==0
def enabled(unit):return run('systemctl','is-enabled',unit)[1] in ('enabled','enabled-runtime')
check('OS RHEL 8',os.path.exists('/etc/redhat-release') and 'Red Hat Enterprise Linux' in open('/etc/redhat-release').read() and 'release 8.' in open('/etc/redhat-release').read(),run('cat','/etc/redhat-release')[1]);check('Architecture',platform.machine() in ('x86_64','aarch64'),platform.machine());check('CPU >= 4',(os.cpu_count() or 0)>=4,os.cpu_count());mem=int(open('/proc/meminfo').readline().split()[1]);check('RAM >= 8 GiB nominal',mem>=7*1024*1024,mem//1024);check('systemd',os.path.isdir('/run/systemd/system'));check('sudo access',os.geteuid()==0 or run('sudo','-n','true')[0]==0,'Noninteractive sudo required by this workflow');check('Swap disabled',len(open('/proc/swaps').read().splitlines())==1);check('Time synchronized',run('timedatectl','show','-p','NTPSynchronized','--value')[1]=='yes');check('Cloud-init complete',run('cloud-init','status')[0]==0 and run('cloud-init','status')[1]=='status: done',run('cloud-init','status')[1]);check('No failed systemd units',run('systemctl','--failed','--no-legend','--plain')[1]=='');emit('Hostname','INFO',socket.gethostname());check('Local disk free >= 20 GiB',shutil.disk_usage('/var/lib').free>=20*1024**3,shutil.disk_usage('/var/lib').free//1024**3)
# Detailed read-only host security checks.
def privileged(*c):return run(*c) if os.geteuid()==0 else run('sudo','-n',*c)
rc,mode=run('getenforce');check('SELinux runtime enforcing',rc==0 and mode=='Enforcing',mode)
rc,txt=run('cat','/etc/selinux/config');settings=dict(re.findall(r'^\s*(SELINUX(?:TYPE)?)\s*=\s*([^#\s]+)',txt,re.M));check('SELinux persistent enforcing',rc==0 and settings.get('SELINUX')=='enforcing',settings.get('SELINUX','unknown'))
rc,txt=run('sestatus');emit('SELinux policy status','INFO' if rc==0 else 'REVIEW',txt)
rc,txt=run('systemctl','is-active','auditd');check('Auditd running',rc==0 and txt=='active',txt)
rc,txt=privileged('ausearch','-m','AVC,USER_AVC','-ts','recent');emit('Recent SELinux AVC denials','PASS' if rc==1 and '<no matches>' in txt else 'REVIEW',txt[-2000:] or 'Inspect audit logs manually')
rc,fw=run('systemctl','is-active','firewalld');erc,boot=run('systemctl','is-enabled','firewalld')
if cfg['role']!='external':
 check('Firewalld runtime inactive (Canal)',fw in ('inactive','unknown') and rc in (3,4),fw)
 check('Firewalld startup disabled (Canal)',boot in ('disabled','masked','not-found'),boot)
 for pkg in ('container-selinux','rke2-selinux','selinux-policy-targeted'):
  rc,txt=run('rpm','-q',pkg);emit('SELinux package '+pkg,'PASS' if rc==0 else 'REVIEW',txt if rc==0 else 'Stage approved compatible RPM before installation or verify RPM installer dependencies: '+txt)
 rc,txt=run('rpm','-q','k3s-selinux');emit('Conflicting k3s-selinux package','FAIL' if rc==0 else 'PASS' if rc==1 and 'not installed' in txt else 'REVIEW',txt)
 rc,txt=privileged('semodule','-l');loaded=any(re.match(r'^rke2(?:\s|$)',line) for line in txt.splitlines());emit('RKE2 SELinux policy loaded','PASS' if rc==0 and loaded else 'REVIEW','Policy loaded' if loaded else 'Confirm policy is loaded before RKE2 starts')
 emit('RKE2 SELinux configuration','REVIEW','Verify effective selinux: true or RKE2_SELINUX=true before startup; RPM installation may configure this automatically')
else:
 emit('Firewalld state (external node)','INFO',fw+' / '+boot)
if fw=='active':
 rc,txt=privileged('firewall-cmd','--get-active-zones');emit('Firewalld active zones','INFO' if rc==0 else 'REVIEW',txt)
 rc,txt=privileged('firewall-cmd','--list-all-zones');emit('Firewalld rules','INFO' if rc==0 else 'REVIEW',txt)
if cfg['role']!='external':
 if active('NetworkManager'):
  rc,txt=run('NetworkManager','--print-config');line=' '.join(x for x in txt.splitlines() if 'unmanaged-devices=' in x);check('NetworkManager CNI exclusions',rc==0 and all(x in line for x in ('flannel*','cali*','tunl*','vxlan.calico')),line)
 check('nm-cloud-setup inactive/disabled',not any(active(x) or enabled(x) for x in ('nm-cloud-setup.service','nm-cloud-setup.timer')))
 check('iptables available',shutil.which('iptables') is not None)
 emit('IPv4 forwarding','PASS' if open('/proc/sys/net/ipv4/ip_forward').read().strip()=='1' else 'REVIEW','RKE2/CNI may configure forwarding; confirm approved baseline')
 for host in sorted(set([urlsplit(u).hostname for u in cfg['urls']] + ([cfg['ha']] if cfg['ha'] else []))):
  try:emit('DNS '+host,'PASS',str(sorted(set(x[4][0] for x in socket.getaddrinfo(host,None)))))
  except OSError as e:emit('DNS '+host,'FAIL',e)
 for dest in cfg['peers']:
  rc,txt=run('ip','route','get',dest);check('Route to '+dest,rc==0,txt)
 for url in cfg['urls']:
  rc,txt=run('curl','-sS','-L','--proto','=https','--proto-redir','=https','--connect-timeout','5','--max-time','15','-o','/dev/null','-w','%{http_code}',url);emit('HTTPS '+url,'PASS' if rc==0 and (txt.startswith('2') or txt in ('401','403')) else 'FAIL',txt+' (401/403 verifies transport only; credentials/artifacts need review)')
 if cfg['offline']:emit('Offline artifacts','REVIEW','Verify pinned release, images, RPMs and checksums separately')
for label,ip in cfg['efs']:
 try:
  with socket.create_connection((ip,2049),3):pass
  emit(label+' EFS TCP 2049 '+ip,'PASS')
 except OSError as e:emit(label+' EFS TCP 2049 '+ip,'FAIL',e)
if cfg['bucket']:
 rc,txt=run('aws','--region',cfg['region'],'s3api','head-bucket','--bucket',cfg['bucket']);check('Pipeline S3 HeadBucket',rc==0,txt)
rc,txt=run('aws','--region',cfg['region'],'s3api','head-object','--bucket','p-up-cdk-01','--key','userdata.sh');check('Bootstrap S3 object accessible',rc==0,txt if rc else 'Metadata accessible')
print(json.dumps(out))
'''
def local(n):
 cfg=dict(nodes[n],urls=a.endpoint,offline=a.offline,efs=efs,bucket=bucket,region=a.region,ha=(a.rke2_endpoint if nodes[n]['group']=='workload' else a.rancher_endpoint if nodes[n]['group']=='rancher' else None),peers=[v['ip'] for k,v in nodes.items() if k!=n and v['group']==nodes[n]['group']])
 try:
  r=subprocess.run(cmd(n,LOCAL,json.dumps(cfg)),capture_output=True,text=True,timeout=240);return n,json.loads(r.stdout) if r.returncode==0 else [['SSH/local checks','FAIL',r.stderr.strip()]]
 except Exception as e:return n,[['SSH/local checks','FAIL',str(e)]]
print('Checking EC2 operating systems, endpoints and storage...',flush=True)
with cf.ThreadPoolExecutor(max_workers=12) as pool:
 for n,result in pool.map(local,nodes):
  for c,s,d in result:record(n,c,s,d)
  print(n,'local checks complete',flush=True)
seen={}
for n,c,s,d in list(rows):
 if c=='Hostname' and nodes[n]['group']!='external':
  k=(nodes[n]['group'],d)
  if k in seen:record(n,'Unique hostname','FAIL','Duplicates '+seen[k])
  else:seen[k]=n
LISTEN=r'''
import selectors,socket,sys,json,time
ip,ports,token=sys.argv[1:];sel=selectors.DefaultSelector();fail={};socks=[]
for proto,port in json.loads(ports):
 try:
  s=socket.socket(socket.AF_INET,socket.SOCK_STREAM if proto=='tcp' else socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind((ip,port));s.setblocking(False)
  if proto=='tcp':s.listen(64)
  sel.register(s,selectors.EVENT_READ,proto);socks.append(s)
 except OSError as e:fail[proto+':'+str(port)]=str(e);s.close()
sel.register(sys.stdin,selectors.EVENT_READ,'stop');print(json.dumps(fail),flush=True);end=time.monotonic()+1800;token=token.encode()
while time.monotonic()<end:
 for key,_ in sel.select(1):
  if key.data=='stop':sys.exit(0)
  try:
   if key.data=='udp':
    data,addr=key.fileobj.recvfrom(256)
    if data==token:key.fileobj.sendto(token,addr)
   else:
    c,_=key.fileobj.accept()
    with c:
     c.settimeout(1);data=b''
     while len(data)<len(token):
      part=c.recv(len(token)-len(data))
      if not part:break
      data+=part
     if data==token:c.sendall(token)
  except OSError:pass
'''
PROBE=r'''
import socket,sys,json,concurrent.futures as cf
jobs=json.loads(sys.argv[1]);token=sys.argv[2].encode()
def test(j):
 name,ip,proto,port=j
 try:
  with socket.socket(socket.AF_INET,socket.SOCK_STREAM if proto=='tcp' else socket.SOCK_DGRAM) as s:
   s.settimeout(4);s.connect((ip,port));s.sendall(token);reply=b''
   while len(reply)<len(token):
    b=s.recv(256)
    if not b:break
    reply+=b
   if reply!=token:raise OSError('Echo mismatch')
  return [name+' '+proto.upper()+' '+str(port),'PASS',ip]
 except OSError as e:return [name+' '+proto.upper()+' '+str(port),'FAIL',ip+' '+str(e)]
with cf.ThreadPoolExecutor(max_workers=8) as p:print(json.dumps(list(p.map(test,jobs))))
'''
base=[('tcp',10250),('tcp',9099),('udp',8472)];api=[('tcp',6443),('tcp',9345)];etcd=[('tcp',2379),('tcp',2380),('tcp',2381)]
cluster={n:v for n,v in nodes.items() if v['group']!='external'};listeners={};token=secrets.token_hex(24)
if a.active:
 print('Starting private-IP-only temporary listeners; no firewall rules changed.',flush=True)
 try:
  import select
  for n,v in cluster.items():
   ports=base+(api+etcd if v['role']=='server' else [])
   r=subprocess.Popen(cmd(n,LISTEN,v['ip'],json.dumps(ports),token),stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True);listeners[n]=r
  ready={}
  for n,r in listeners.items():
   try:
    if not select.select([r.stdout],[],[],20)[0]:raise RuntimeError('Listener startup timeout')
    errors=json.loads(r.stdout.readline());ready[n]=errors
    record(n,'Temporary listener bind','PASS' if not errors else 'FAIL',errors)
   except Exception as e:record(n,'Temporary listener bind','FAIL',e)
  def probe(n):
   v=cluster[n];jobs=[]
   for dest,d in cluster.items():
    if dest==n or d['group']!=v['group']:continue
    ports=base+(api if d['role']=='server' else [])+(etcd if d['role']==v['role']=='server' else [])
    jobs.extend((dest,d['ip'],pr,pt) for pr,pt in ports if dest in ready and pr+':'+str(pt) not in ready[dest])
   # HA address tests are deferred because this stack has no load balancer and health checks may require real services.
   try:
    r=subprocess.run(cmd(n,PROBE,json.dumps(jobs),token),capture_output=True,text=True,timeout=300);return n,json.loads(r.stdout) if r.returncode==0 else [['Peer probes','FAIL',r.stderr]]
   except Exception as e:return n,[['Peer probes','FAIL',str(e)]]
  with cf.ThreadPoolExecutor(max_workers=6) as pool:
   for n,result in pool.map(probe,cluster):
    for c,s,d in result:record(n,c,s,d)
    print(n,'peer connectivity checks complete',flush=True)
 finally:
  for r in listeners.values():
   try:r.stdin.close()
   except OSError:pass
  for r in listeners.values():
   try:r.wait(timeout=5)
   except subprocess.TimeoutExpired:r.terminate()
else:record('STACK','Active TCP/UDP mesh','REVIEW','Run again with --active after authorization')
for group,endpoint in [('workload',a.rke2_endpoint),('rancher',a.rancher_endpoint)]:
 record(group,'HA registration/API endpoint','REVIEW',('Verify DNS, TCP 9345/6443, TLS SAN and backend health after service startup: '+endpoint) if endpoint else 'No fixed HA endpoint supplied; provision or confirm existing endpoint')
record('STACK','Installation acceptance','REVIEW','Confirm selected RKE2 version supports RHEL 8, approved artifacts/registry access, SELinux policy, pod/service CIDR non-overlap, STIG and EFS IAM/TLS mount. NodePort and alternate CNI not tested.')
with open(a.report,'w',newline='') as f:
 w=csv.writer(f);w.writerow(['Node','Check','Status','Detail']);w.writerows(rows)
counts={s:sum(r[2]==s for r in rows) for s in ('PASS','FAIL','REVIEW','INFO')}
print('\n'+'-'*78);print('NODE                     PASS   FAIL   REVIEW   RESULT')
for n in ['STACK','workload','rancher']+list(expected):
 c={s:sum(r[0]==n and r[2]==s for r in rows) for s in ('PASS','FAIL','REVIEW')};print(f'{n:24} {c["PASS"]:5} {c["FAIL"]:6} {c["REVIEW"]:8}   '+('FAIL' if c['FAIL'] else 'REVIEW' if c['REVIEW'] else 'PASS' if c['PASS'] else 'N/A'))
print(counts);print('Result:', 'NOT READY' if counts['FAIL'] else 'CHECKS PASSED — MANUAL GATES REMAIN' if counts['REVIEW'] else 'READY');print('CSV:',a.report)
sys.exit(1 if counts['FAIL'] else 2 if counts['REVIEW'] else 0)
PY
