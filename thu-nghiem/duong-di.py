import sys,os,subprocess,json,time,socket,shutil,threading
S=os.getcwd(); X=sys.argv[1]; H=S+'/'+X; shutil.rmtree(H,ignore_errors=True)
SUP=H+'/Library/Application Support/BatonBar'; CC=H+'/Library/Application Support/Claude/claude-code-sessions/a/b'
for d in(H+'/.claude/sessions',H+'/.claude/projects/p',H+'/Claude/trao-doi',SUP,CC): os.makedirs(d)
U='aaaaaaaa-1111-4222-8333-000000000001'; V='aaaaaaaa-1111-4222-8333-000000000002'
env={'CFFIXED_USER_HOME':H,'HOME':H,'BATONBAR_SOCKET':H+'/h.sock','BATONBAR_NOTES':H+'/n.md','BATONBAR_DOWNLOADS':H,'BATONBAR_RENDER_CMD':'/dev/null','PATH':'/usr/bin:/bin'}
app=subprocess.Popen([S+'/Thu'+X+'.app/Contents/MacOS/Thu'],env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
L=[]; threading.Thread(target=lambda:[L.append(l.strip()) for l in app.stdout],daemon=True).start()
def cmd(c):
    n=len(L); app.stdin.write(c+'\n'); app.stdin.flush(); t=time.time()
    while time.time()-t<3:
        for x in L[n:]:
            if x.startswith('tk '): return x.split('| bảng:')[0].replace('"',"'")
        time.sleep(.02)
    return ''
fake=subprocess.Popen(['/bin/sleep','300']); woke=[]; W=[]
def reg(st,pid): json.dump({'pid':pid,'sessionId':U,'entrypoint':'claude-desktop','status':st,'name':'Phiên A'},open(H+'/.claude/sessions/%d.json'%pid,'w'))
def focus(u): json.dump({'cliSessionId':u,'lastFocusedAt':time.time()*1000},open(f'{CC}/{u}.json','w'))
def waiter():
    # hook thật, cha là "claude" giả; nhận mã 2 thì ghi vào nhật ký phiên như Claude Code làm
    i=len(W); inp=f'{H}/in.json'; json.dump({"session_id":U,"hook_event_name":"Stop"},open(inp,'w'))
    out=open(f'{H}/w{i}','w+'); p=subprocess.Popen(['/bin/sh','-c','sleep .2; exec "$0" "$@"',S+'/claude',S+'/claude-hook','1',inp],env=env,stdout=out,stderr=out); W.append(p)
    json.dump({'pid':p.pid,'sessionId':U,'entrypoint':'claude-desktop'},open(f'{H}/.claude/sessions/{p.pid}.json','w')); time.sleep(.6); os.remove(f'{H}/.claude/sessions/{p.pid}.json')
    def follow():
        while p.poll() is None and app.poll() is None:
            x=open(f'{H}/w{i}').read()
            if 'thoat 2' in x: woke.append(x); open(T,'a').write(json.dumps({'type':'user','message':x},ensure_ascii=False)+'\n'); return
            time.sleep(.05)
    threading.Thread(target=follow,daemon=True).start()
T=H+f'/.claude/projects/p/{U}.jsonl'; open(T,'w').write('{}\n'); reg('idle',fake.pid); focus(U)
def ev(e,**k):
    s=socket.socket(socket.AF_UNIX); s.connect(H+'/h.sock'); s.sendall((json.dumps({"event":e,"session":U,"cwd":"/tmp","pids":[fake.pid],"agentPid":fake.pid,"source":"Claude",**k})+'\n').encode()); s.close()
def ticket(n,p=None): open(f'{H}/Claude/trao-doi/{n}.md','w').write(f'---\ntu: Codex\ngui: Claude\nviec: {n}\n'+(f'du-an: {p}\n' if p else '')+'---\nx\n')
def pj(c):
    n=len(L); app.stdin.write(c+'\n'); app.stdin.flush(); time.sleep(.5); return ' '.join(L[n:]).replace(chr(92),'').replace(chr(34),chr(39))
def until(f,s):
    t=time.time()
    while time.time()-t<s:
        r=cmd('tk xem')
        if f(r): return r
        time.sleep(.15)
    return ''
def ok(n,c,extra=''): print('ĐẠT ' if c else 'HỎNG',n,'' if c else (extra or cmd('tk xem'))[:400],flush=True)
t0=time.time()
while time.time()-t0<8 and not os.path.exists(H+'/h.sock'): time.sleep(.05)
time.sleep(.5)
try:
    pj('clipon')
    if X=='D':
        focus(V); g='pj ghep Nhom Codex=cx:'+V+'=CB Claude='; Z='aaaaaaaa-1111-4222-8333-000000000003'
        pj(g+U+'=Phiên%20A'); waiter(); ev('Stop',summary='x')
        ticket('m1','Nhom'); until(lambda r:'m1>Claude' in r,9); reg('busy',fake.pid); cmd('tk now m1'); r=until(lambda r:"giữ ['m1']" in r,4)
        pj(g+Z+'=Phiên%20Z'); r=cmd('tk xem'); ok('đổi nhóm khi phiếu đang chờ: hủy chờ','giữ []' in r and 'Ô nhận của phiếu vừa đổi' in r)
        reg('idle',fake.pid); ev('Stop',summary='x'); time.sleep(3); r=cmd('tk xem'); ok('không gửi vào ô cũ, phiếu còn',len(woke)==0 and "'m1'" in r and 'sổ 0' in r)
        pj(g+U+'=Phiên%20A'); until(lambda r:'m1>Claude=Phiên A*' in r,5); reg('busy',fake.pid); cmd('tk now m1'); until(lambda r:"giữ ['m1']" in r,4)
        reg('idle',fake.pid); ev('Stop',summary='x'); until(lambda r:"m1!" in r,2); pj(g+Z+'=Phiên%20Z'); time.sleep(3); r=cmd('tk xem'); ok('đổi nhóm trong 2 giây sắp gửi: không gửi',len(woke)==0 and 'giữ []' in r)
        pj(g+U+'=Phiên%20A'); ticket('m2','Nhom'); until(lambda r:'m1>' in r and 'm2>' in r,9); cmd('tk now m1'); r=cmd('tk now m2'); ok('hai phiếu sát nhau: phiếu sau bị từ chối rõ ràng','Ô này đang nhận phiếu khác' in r)
        until(lambda r:"'m1'" not in r,6); time.sleep(2.5); waiter(); ev('Stop',summary='x'); until(lambda r:'m2>' in r,6); cmd('tk now m2'); r=until(lambda r:"'m2'" not in r,6); ok('rồi gửi được phiếu sau, mỗi phiếu một lần',len(woke)==2 and 'm1.md' in woke[0] and 'm2.md' in woke[1])
        raise SystemExit
    if X=='E':
        focus(V); time.sleep(.05); focus(U); g='pj ghep Nhom Codex=cx:'+V+'=CB Claude='+U+'=Phiên%20A'; pj(g)
        ticket('d1','Nhom'); until(lambda r:'d1' in r,7); cmd('tk hand'); time.sleep(.25); focus(V); time.sleep(.9); r=until(lambda r:'đang mở ô khác' in r and "'d1'" in r,6); ok('đổi ô ngay sau khi bấm Dán: không dán, phiếu còn',r and not any('DÁN VÀO' in x for x in L))
        focus(U); time.sleep(.3); cmd('tk hand'); time.sleep(1); cmd('tk xem'); ok('mở lại đúng ô thì dán được',any('DÁN VÀO Claude' in x for x in L))
        long='a'*40; pj('pj ghep '+long+' Codex=cx:'+V+'=CB Claude='+U+'=Phiên%20A'); ticket('dài',long+'1'); time.sleep(4.5); r=cmd('tk xem'); ok('tên dài hơn 40 không khớp nhầm nhóm',"'dài'" in r and '*' not in r)
        r=pj('pj mo '+S+'/moi.png'); time.sleep(.6); r=pj('pj hien'); ok('cửa sổ ghép không khóa app','modal false' in r,r)
        n=len(L); ticket('lúc ghép'); r=until(lambda r:'lúc ghép' in r,7); ok('đang ghép: phiếu mới vẫn tới (đồng hồ vẫn chạy)',r)
        k=socket.socket(socket.AF_UNIX); k.connect(H+'/h.sock'); k.sendall((json.dumps({"event":"PermissionRequest","session":U,"cwd":"/tmp","pids":[fake.pid],"agentPid":fake.pid,"source":"Claude","tool_name":"Bash","tool_input":{"command":"ls"}})+'\n').encode()); time.sleep(.5); r=pj('shown'); k.close(); ok('đang ghép: yêu cầu duyệt vẫn hiện','approval' in r and "duyệt ['Claude']" in r,r)
        pj('pj ten '+'b'*41); r=pj('pj luu'); ok('tên quá dài: báo, chưa lưu','cửa sổ mở' in r and 'bbb' not in r,r)
        r=pj('pj huy'); ok('đóng cửa sổ','cửa sổ đóng' in r,r)
        o=[]
        for w in ('viet phieu gui Codex','viết PHIẾU','chào bạn'):
            p=subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':w}),capture_output=True,text=True,env=env).stdout; o.append('du-an: '+long in p)
        ok('gõ phieu không dấu vẫn được nhắc du-an',o==[True,True,False],str(o))
        k2=socket.socket(socket.AF_UNIX); k2.connect(H+'/h.sock'); k2.settimeout(2)
        k2.sendall((json.dumps({"event":"PermissionRequest","session":U,"cwd":"/tmp","pids":[fake.pid],"agentPid":fake.pid,"source":"Claude","tool_name":"Bash","tool_input":{"command":"x"*20500}})+'\n').encode())
        time.sleep(.5); r1=pj('duyet allow'); r2=pj('duyet pass'); got=k2.recv(32).decode() if r2 else ''; k2.close()
        ok('yêu cầu duyệt quá 20.000 ký tự: chặn Cho phép, chỉ cho pass/deny','Claude:true' in r1 and 'duyet []' in r2 and got=='pass\n',f'{r1} | {r2} | {got!r}')
        ticket('tu-dan')
        open(f'{H}/Claude/trao-doi/cho-codex.md','w').write('---\ntu: Antigravity\ngui: Codex\nviec: cho-codex\n---\nx\n')
        until(lambda r:"'tu-dan'" in r and "'cho-codex'" in r,8)
        P=f'{H}/Claude/trao-doi/tu-dan.md'
        # Ca 1, 2, 3: khác thư mục, chỉ nhắc đến phiếu, tên có khoảng trắng -> KHÔNG ẩn phiếu
        for bad in (f'Xem phiếu: /other/trao-doi/tu-dan.md', f'Đừng xử lý tệp {P} nhé', f'Xem phiếu: {P} copy.md'):
            subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':bad}),capture_output=True,text=True,env=env)
        time.sleep(.5); r_bad=cmd('tk xem')
        ok('tự dán: khác thư mục / chỉ nhắc / tên có khoảng trắng không ẩn nhầm',"'tu-dan'" in r_bad,r_bad)
        # Ca 4: CRLF thật không nuốt nội dung dòng sau và vẫn ẩn đúng phiếu dòng đầu
        subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':f'Xem phiếu: {P}\r\n{H}/Claude/trao-doi/cho-codex.md'}),capture_output=True,text=True,env=env)
        r=until(lambda r:"'tu-dan'" not in r,5)
        ok('tự dán: CRLF không nuốt dòng sau và ẩn đúng phiếu dòng đầu',bool(r) and "'cho-codex'" in cmd('tk xem'),cmd('tk xem'))
        # Ca 5: dấu câu cuối dòng (P.) vẫn ẩn đúng phiếu; sai app không ẩn nhầm
        ticket('dau-cau')
        until(lambda r:"'dau-cau'" in r,8)
        subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':f'Xem phiếu: {H}/Claude/trao-doi/dau-cau.md.\nXem phiếu: {H}/Claude/trao-doi/cho-codex.md'}),capture_output=True,text=True,env=env)
        r2=until(lambda r:"'dau-cau'" not in r,5)
        ok('tự dán: dấu câu cuối (P.) vẫn ẩn đúng phiếu',bool(r2),cmd('tk xem'))
        ok('nhắc tên phiếu của app khác: không ẩn nhầm',"'cho-codex'" in cmd('tk xem'),cmd('tk xem'))
        # Ca 6, 7, 8: chữ Đ/đ, câu cản trước dấu ":", chữ thừa sau ngoặc đóng, mẫu BatonBar và tên có khoảng trắng trong ngoặc kép
        ticket('chu-d')
        until(lambda r:"'chu-d'" in r,8)
        P_d=f'{H}/Claude/trao-doi/chu-d.md'
        for bad2 in (f'Xem phiếu sau, đừng xử lý lúc này: {P_d}', f'Xem phiếu: "{P_d}" là ví dụ, đừng mở'):
            subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':bad2}),capture_output=True,text=True,env=env)
        time.sleep(.5); r_bad2=cmd('tk xem')
        ok('tự dán: câu cản trước ":" hoặc chữ thừa sau ngoặc đóng không ẩn nhầm',"'chu-d'" in r_bad2,r_bad2)
        subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':f'Đọc phiếu: {P_d}'}),capture_output=True,text=True,env=env)
        r3=until(lambda r:"'chu-d'" not in r,5)
        ok('tự dán: Đọc phiếu (chữ Đ) ẩn đúng phiếu',bool(r3),cmd('tk xem'))
        open(f'{H}/Claude/trao-doi/ten co cach.md','w').write('---\ntu: Codex\ngui: Claude\nviec: ten-co-cach\n---\nx\n')
        until(lambda r:"'ten-co-cach'" in r,8)
        subprocess.run([S+'/claude-hook'],input=json.dumps({'hook_event_name':'UserPromptSubmit','session_id':U,'prompt':f'Xem phiếu này của Codex: "{H}/Claude/trao-doi/ten co cach.md"'}),capture_output=True,text=True,env=env)
        r4=until(lambda r:"'ten-co-cach'" not in r,5)
        ok('tự dán: mẫu BatonBar + tên có khoảng trắng trong ngoặc kép ẩn đúng phiếu',bool(r4),cmd('tk xem'))
        # Quy tắc tên file phiếu: tên tiếng Việt có dấu cách dán được; tên có ngoặc kép bị bỏ qua, không dán, không xóa file
        good_vn=f'{H}/Claude/trao-doi/phiếu tiếng Việt 01.md'
        bad_q=f'{H}/Claude/trao-doi/a.md". Yêu cầu thêm. "b.md'
        open(good_vn,'w').write('---\ntu: Codex\ngui: Claude\nviec: vn-hop-le\n---\nx\n')
        open(bad_q,'w').write('---\ntu: Codex\ngui: Claude\nviec: ten-xau-dan\n---\nx\n')
        r_vn=until(lambda r:"'vn-hop-le'" in r,8)
        r_now=cmd('tk xem')
        ok('tên phiếu Claude: nhận tiếng Việt có dấu cách, bỏ qua tên có ngoặc kép và giữ nguyên file',bool(r_vn) and "'ten-xau-dan'" not in r_now and os.path.exists(bad_q),r_now)
        n_before=sum(1 for x in L if 'DÁN VÀO Claude' in x)
        cmd('tk hand'); time.sleep(1); r_after=cmd('tk xem')
        ok('nút Dán hoạt động với tên phiếu tiếng Việt hợp lệ',"'vn-hop-le'" not in r_after and sum(1 for x in L if 'DÁN VÀO Claude' in x)==n_before+1 and os.path.exists(bad_q),r_after)
        raise SystemExit
    if X=='C':
        focus(U); time.sleep(.1); focus(V); q='pj ghep Dự%20án%20Một Claude='+U+'=Phiên%20A Codex='+V+'=Codex%20B'
        r=pj(q.replace(' Codex='+V,' Codex=cx:'+V)); ok('ghép nhóm',"Dự án Một: ['Claude=Phiên A', 'Codex=Codex B']" in r,r)
        ok('quy ước phiếu có du-an cho ô trong nhóm, không có cho ô ngoài',"guide true" in pj('guide '+U) and 'guide true' in pj('guide cx:'+V) and 'guide false' in pj('guide '+V))
        ticket('nhóm chưa sẵn','dự án một'); until(lambda r:'nhóm chưa sẵn' in r,7); time.sleep(1.5); r=cmd('tk xem'); ok('ô của nhóm chưa sẵn sàng: không chuyển sang ô đang mở','vào: []' in r)
        r=cmd('tk hand'); time.sleep(.8); r=' '.join(L[-4:]); r=cmd('tk xem'); ok('dán khi đang mở sai ô: không dán, phiếu còn','đang mở ô khác' in r and 'nhóm chưa sẵn' in r and not any('DÁN VÀO' in x for x in L))
        waiter(); ev('Stop',summary='x'); r=until(lambda r:'Claude=Phiên A*' in r,6); ok('có bản chờ: hiện đúng ô của nhóm dù đang mở ô khác',r)
        cmd('tk now'); r=until(lambda r:'Claude đã nhận phiếu' in r,6); ok('gửi luôn vào ô nền của nhóm, đúng một lần',r and len(woke)==1)
        ticket('không nhóm'); until(lambda r:'không nhóm' in r,7); time.sleep(1.2); waiter(); ev('Stop',summary='x'); time.sleep(1.5); r=cmd('tk xem'); ok('phiếu không có du-an vẫn theo ô đang mở (V chưa sẵn)','vào: []' in r)
        focus(U); r=until(lambda r:'Claude=Phiên A ' in r.replace("'",' '),40); ok('mở ô A thì phiếu không nhóm vào A',r and 'A*' not in r); cmd('tk drop')
        ticket('dán đúng','DỰ ÁN MỘT'); until(lambda r:'dán đúng' in r,7); cmd('tk hand'); time.sleep(.8); cmd('tk xem'); ok('đang mở đúng ô: dán bình thường',any('DÁN VÀO Claude' in x for x in L))
        ticket('lạ','Chưa có'); until(lambda r:'lạ' in r,7); r=until(lambda r:'lạ>Claude=Phiên A' in r,6); ok('dự án chưa ghép: theo ô đang mở',r and '*' not in r); cmd('tk drop')
        r=pj('pj sua '+S+'/form.png'); time.sleep(.5); r=' '.join(L[-3:]); ok('hộp thoại sửa giữ đúng ô đã chọn','form Dự án Một' in r and 'Claude=Phiên A' in r,r)
        r=pj('pj ghep Hai Claude='+U+'=Phiên%20A Antigravity=ag:'+V+'=AG'); ok('một ô chỉ thuộc một nhóm',"Dự án Một: ['Codex=Codex B']" in r and 'Hai: ' in r,r)
        pj('settab home'); pj('key'); time.sleep(.6); pj('snap '+S+'/nhom.png')
        r=pj('pj xoa'); ok('xóa nhóm','Dự án Một' not in r and 'Hai' in r,r)
        d=subprocess.run(['defaults','read',os.environ.get('BATONBAR_TEST_BID','io.github.saltnist.batonbar.audit.clC'),'projects'],capture_output=True,env={**os.environ}).returncode; ok('nhóm được lưu lại',d==0)
        raise SystemExit
    if X=='A':
        ticket('một'); r=until(lambda r:"['một']" in r,7); time.sleep(1.2); r=cmd('tk now'); ok('chưa có bản chờ: chỉ có nút Dán, bấm gửi không làm gì',"vào: []" in r and 'sổ 0' in r)
        waiter(); ev('UserPromptSubmit',turn=True,sent=time.time()); ev('Stop',summary='x'); r=until(lambda r:'Claude=Phiên A' in r,5); ok('Claude xong lượt: hiện Gửi luôn kèm tên phiên',r)
        cmd('tk now'); cmd('tk now'); r=until(lambda r:'Claude đã nhận phiếu' in r,6); ok('gửi lúc rảnh, bấm hai lần chỉ gửi một',r and len(woke)==1 and 'một.md' in woke[0])
        print('  câu nhận được:',woke[0].splitlines()[0] if woke else '-')
        raise SystemExit
    base=len(woke)
    waiter(); ticket('hai'); reg('busy',fake.pid); ev('UserPromptSubmit',turn=True,sent=time.time()); until(lambda r:"'hai'" in r and 'Claude=' in r,8)
    cmd('tk now'); r=until(lambda r:"giữ ['hai']" in r,4); ok('Claude bận: giữ phiếu, chưa gửi',r and len(woke)==0)
    waiter(); reg('idle',fake.pid); ev('Stop',summary='x'); r=until(lambda r:'Claude đã nhận phiếu' in r,8); ok('Claude xong: gửi đúng một lần',r and len(woke)==1 and 'hai.md' in woke[0])
    waiter(); ticket('ba'); reg('busy',fake.pid); until(lambda r:"'ba'" in r and 'Claude=' in r,8); cmd('tk now'); until(lambda r:"giữ ['ba']" in r,4)
    reg('idle',fake.pid); ev('Stop',summary='x'); time.sleep(.5); ev('UserPromptSubmit',turn=True,sent=time.time()); reg('busy',fake.pid); r=until(lambda r:'Phiên vừa có lượt mới' in r,3); time.sleep(3); ok('bạn gõ câu mới lúc sắp gửi: trả phiếu về',r and len(woke)==1)
    cmd('tk now'); until(lambda r:"giữ ['ba']" in r,4); cmd('tk huy'); reg('idle',fake.pid); ev('Stop',summary='x'); time.sleep(3.5); r=cmd('tk xem'); ok('Hủy gửi: không gửi, phiếu còn nguyên',len(woke)==1 and "'ba'" in r and 'giữ []' in r)
    until(lambda r:'Claude=' in r,5); focus(V); r=cmd('tk now'); time.sleep(1.5); r=cmd('tk xem'); ok('vừa đổi ô chat: không gửi nhầm',len(woke)==1 and 'Chưa gửi' in r)
finally:
    app.kill(); fake.kill(); [p.kill() for p in W]
