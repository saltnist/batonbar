import os,subprocess,json,time,socket,signal,shutil
S=os.getcwd(); H=S+'/T'; shutil.rmtree(H,ignore_errors=True); os.makedirs(H+'/.claude/sessions'); os.makedirs(H+'/Library/Application Support/BatonBar')
U='aaaaaaaa-1111-4222-8333-000000000001'; P=H+'/Library/Application Support/BatonBar/cho/'+U
open('in.json','w').write(json.dumps({"session_id":U,"hook_event_name":"Stop","last_assistant_message":"x"}))
env={'CFFIXED_USER_HOME':H,'HOME':H,'BATONBAR_SOCKET':H+'/none','PATH':'/usr/bin:/bin'}
def start(n,entry='claude-desktop'):
    f=open('out.txt','w'); p=subprocess.Popen(['/bin/sh','-c','sleep .3; exec "$0" "$@"',S+'/claude',S+'/claude-hook',str(n),'in.json'],env=env,stdout=f,stderr=f)
    json.dump({'pid':p.pid,'sessionId':U,'entrypoint':entry,'status':'idle'},open(f'{H}/.claude/sessions/{p.pid}.json','w')); time.sleep(.3+.4*n+.5); return p
def kids(p): return [int(x) for x in subprocess.run(['pgrep','-P',str(p.pid)],capture_output=True,text=True).stdout.split()]
def conn(b):
    s=socket.socket(socket.AF_UNIX); s.settimeout(3); s.connect(P); s.sendall(b) if b else None; return s
def ok(n,c): print('ĐẠT ' if c else 'HỎNG',n)
p=start(4); time.sleep(.6); out=open('out.txt').read(); ok('4 lượt liền chỉ còn một bản chờ',out.count('thoat 0')==3 and len(kids(p))==1)
k=kids(p)[0]; fp=subprocess.run(['footprint','-p',str(k)],capture_output=True,text=True).stdout.splitlines()
print('  bộ nhớ:',[l.strip() for l in fp if 'ootprint' in l][:2], subprocess.run(['ps','-o','rss=,time=,wq=','-p',str(k)],capture_output=True,text=True).stdout.strip())
conn(b'').close(); conn(b'gui thieu xuong dong').close(); time.sleep(.3); ok('hỏi thử và câu bị cắt không làm nó thoát',kids(p)==[k])
c0=subprocess.run(['ps','-o','time=','-p',str(k)],capture_output=True,text=True).stdout.strip()
s=conn('gui Xem phiếu này của Codex: "/a/thử.md"\n'.encode()); ok('báo đã nhận',s.recv(9)==b'ok\n'); time.sleep(.3); out=open('out.txt').read()
ok('thoát mã 2 kèm đúng câu','Xem phiếu này của Codex: "/a/thử.md"' in out and 'thoat 2' in out and not os.path.exists(P)); p.kill()
p=start(1); k=kids(p)[0]; p.kill(); time.sleep(.4); ok('phiên đóng thì tự thoát và dọn',subprocess.run(['ps','-p',str(k)],capture_output=True).returncode==1 and not os.path.exists(P)); 
p=start(1); k=kids(p)[0]; os.kill(k,15); time.sleep(.3); ok('bị SIGTERM thì dọn',not os.path.exists(P)); p.kill()
p=start(1); k=kids(p)[0]; os.kill(k,9); time.sleep(.2); a=os.path.exists(P); p.kill(); p=start(1); ok('file sót được thay',a and len(kids(p))==1); p.kill(); time.sleep(.2)
p=start(1,'cli'); ok('phiên Terminal thì không chờ',kids(p)==[] and not os.path.exists(P)); p.kill()

p=start(1); a=kids(p)[0]; os.kill(a,signal.SIGSTOP); q=start(1); time.sleep(1.8); b=kids(q)[0]; os.kill(a,15); os.kill(a,signal.SIGCONT); time.sleep(.4)
gone=subprocess.run(['ps','-o','stat=','-p',str(a)],capture_output=True,text=True).stdout.strip(); s=conn('gui sau\n'.encode()); got=s.recv(9)
ok('bản cũ bị treo rồi tắt: bản mới vẫn nhận được',got==b'ok\n' and gone in('','Z') or print(gone,got)); [x.kill() for x in(p,q)]
p=start(1); a=kids(p)[0]; q=start(1); r=start(1); time.sleep(.5); ok('ba bản nối nhau: còn đúng một',sum(len(kids(x)) for x in(p,q,r))==1 and os.path.exists(P)); [x.kill() for x in(p,q,r)]
