"""Real Chromium interactions with offline B107 UI demonstrator, not native hardware."""
import argparse, json, shutil
from pathlib import Path
from playwright.sync_api import sync_playwright
ROOT=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser();p.add_argument('--output',type=Path);p.add_argument('--round',type=int,choices=range(1,6));args=p.parse_args()
with sync_playwright() as pw:
    binary=shutil.which('chromium') or shutil.which('chromium-browser')
    browser=pw.chromium.launch(executable_path=binary,args=['--no-sandbox']) if binary else pw.chromium.launch()
    for n,(width,height,scheme,scale) in enumerate([(390,844,'light',1),(320,640,'dark',1),(430,932,'light',1.5),(375,667,'dark',1.25),(390,844,'dark',1.75)],1):
        if args.round is not None and args.round != n: continue
        page=browser.new_page(viewport={'width':width,'height':height},color_scheme=scheme,reduced_motion='reduce' if n==5 else 'no-preference');page.set_default_timeout(5000)
        errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
        page.set_content((ROOT/'Documentation/preview/index.html').read_text(encoding='utf-8'));page.evaluate(f"document.documentElement.style.fontSize='{scale*16}px'")
        page.evaluate("window.demoDelayScale=0.18")
        clicks=0;checks=0;journeys=0
        def state(): return page.evaluate('JSON.parse(JSON.stringify(s))')
        def check(pred, name):
            global checks
            assert pred,name;checks+=1
        def click(a):
            global clicks
            page.locator(f'[data-action="{a}"]').first.click();clicks+=1
            check(not errors, f'{a}: {errors}')
            check(page.evaluate('document.documentElement.scrollWidth <= innerWidth+1'),f'{a}: horizontal overflow')
        def at(v):check(state()['page']==v,f'expected {v}, got {state()["page"]}')
        def reset():page.evaluate('reset()');at('home')
        def wait_at(v):page.wait_for_function('(v)=>s.page===v',arg=v,timeout=20000);at(v)
        def snap(name):
            if n==1 and args.output:
                args.output.mkdir(parents=True,exist_ok=True);page.screenshot(path=str(args.output/f'{name}.png'),full_page=True)
        def first(mode,storage=True):
            click(mode);at('choose');click('chooseCar');at('consent');check(state()['authWrites']==0,'no automatic authorization');click('authorize');at('pair');click('p');at('auth');click('authDone' if storage else 'storageFail');
            if mode=='speed' and storage:wait_at('park')
            else:at('ready')
        reset();snap('home');first('link');snap('ready');click('saveLink');at('finished');click('save');click('tab:records');at('records');journeys+=1
        reset();click('link');click('chooseCar');click('authorize');click('interrupt');at('home');click('link');at('draft');check(state()['authWrites']==1,'draft did not write');click('resume');at('consent');click('authorize');click('p');click('authFail');at('failed');click('publicSummary');check('脱敏摘要' in state()['notice'],'privacy summary');click('draftRetry');click('authDone');at('ready');journeys+=1
        reset();first('link',False);check(page.locator('[data-action="park"]').count()==0,'storage blocks capture');click('saveLink');at('finished');journeys+=1
        reset();first('speed');at('park');click('sensorMissing');at('sensor');click('parkDone');at('duration');click('captureOptions');page.locator('[data-action="duration"]').select_option('1800');check(state()['duration']==1800,'duration');snap('duration');click('ride');at('ride');snap('ride');click('disconnect');check(state()['phoneOnly'],'degraded');click('recover');click('endRide');at('endConfirm');click('continueRide');at('ride');click('endRide');click('saveRide');at('finished');snap('result');click('tab:home');click('speed');wait_at('park');check(state()['authWrites']==1,'no second authorization');journeys+=1
        reset();click('keys');snap('keys');page.wait_for_function("s.page==='keys' && s.keyPhase==='press'");check(page.locator('.cue.live').evaluate("e=>getComputedStyle(e).animationName") == ('none' if n==5 else 'cuePulse'),'motion preference');check(page.locator('[data-action="keyNext"]').count()==0,'no manual advance');wait_at('finished');check(state()['keys']==7,'all seven windows automatic');journeys+=1
        reset();click('tools');click('group:capture');click('tool:professional');click('tool:supplemental');wait_at('keyDone');click('supplemental');click('phoneRide');at('phoneRide');click('phoneSaved');at('keyDone');check(state()['phoneDone'],'phone capture retained');click('supplemental');click('projectNo');at('finished');journeys+=1
        reset();click('keys');click('keyPause');old=(state()['keys'],state()['keyAttempt'],state()['keyPhase']);page.wait_for_timeout(650);check(old==(state()['keys'],state()['keyAttempt'],state()['keyPhase']),'pause froze auto cue');click('keyResume');click('keyPartial');at('finished');page.wait_for_timeout(500);at('finished');journeys+=1
        reset();click('tools');at('tools');snap('tools')
        for group,entries in [('capture',['professional','broadcast','projection']),('analysis',['logs','pklg','network']),('history',['keyhistory','legacy']),('mac',['macble','macnet','applelogs'])]:
            click('group:'+group);at('group:'+group)
            for entry in entries:
                click('tool:'+entry);at('tool:'+entry)
                for child in {'professional':['full','manual','return','gatt'],'legacy':['legacyKeys','legacyCapture','legacyProjection','legacyReport']}.get(entry,[]):click('tool:'+child);at('tool:'+child);click('back');at('tool:'+entry)
                click('back');at('group:'+group)
            click('back');at('tools')
        click('group:settings');page.locator('[data-action="toggle:autoConnect"]').uncheck();check(not state()['autoConnect'],'toggle persisted');page.locator('[data-action="toggle:stepFeedback"]').uncheck();page.locator('[data-action="toggle:dataFeedback"]').uncheck();click('back');at('tools');click('about');at('about');click('back');click('guide');at('guide');
        for guide in ['connection','speed','keys','records','special','data']:click('guide:'+guide)
        journeys+=1
        reset();click('tools');click('group:capture');snap('specialist');click('tool:broadcast');snap('broadcast');click('task:broadcast:scan');click('task:broadcast:select');check(page.get_by_text('本机广播记录',exact=True).count()==0,'hide radio history during recording');page.wait_for_function("s.toolState.broadcast==='saved'",timeout=15000);check(page.get_by_text('本机记录已保存（模拟）').is_visible(),'radio auto saved');click('back');click('tool:professional');click('tool:gatt');click('task:gatt:select');click('task:gatt:subscribe');click('task:gatt:running');check(page.get_by_text('历史 GATT 原件',exact=True).count()==0,'hide GATT history when active');click('task:gatt:saved');click('back');click('back');click('tool:projection');click('task:projection:running');check(page.get_by_text('已保存投屏记录',exact=True).count()==0,'hide history while observing');click('task:projection:visible');check(state()['toolState']['projection']=='saved' and state()['projectionOutcome']=='visible','single confirmation saves');snap('projection');click('back');click('back');journeys+=1
        click('group:analysis');snap('analysis');click('tool:pklg');click('task:pklg:saved');snap('pklg');check(not page.get_by_text('文件大小、检查范围、ATT、HID。').is_visible(),'stats collapsed');page.get_by_text('详细统计',exact=True).click();check(page.get_by_text('文件大小、检查范围、ATT、HID。').is_visible(),'stats expand');click('back');click('tool:network');check(page.locator('[data-action="task:network:before"]').is_disabled(),'no consent no test');click('task:network:consent');click('task:network:before');check(page.locator('[data-action="task:network:after"]').is_disabled(),'new consent required');click('task:network:consent');click('task:network:after');snap('network');click('task:network:idle');check(page.locator('[data-action="task:network:before"]').is_disabled(),'reset requires consent');click('back');click('tool:logs');click('task:logs:saved');check(page.get_by_text('本轮已保留 1 份（模拟）').is_visible(),'import saved');click('back');journeys+=1
        reset();click('batch');at('batch');
        for batch in ['keys','projection','full']:click('batch:'+batch);at('batchPlan');click('tool:full');at('tool:full');click('back');click('back');at('batch')
        journeys+=1
        reset();click('tab:records');at('records');snap('records');check(not page.locator('[data-action="sel:p1"]').is_visible(),'raw collapsed');click('raw');check(page.locator('[data-action="sel:p1"]').is_visible(),'raw visible');click('sel:s1');click('export');check(set(state()['archive']['ids'])=={'s1','p1'},'export associated raw');click('import');click('importDone');check(state()['archiveOutdated'],'snapshot stale');click('clearArchive');click('selectMenu');click('selectAll');check(len(state()['selected'])==len(state()['records']),'all');click('selectMenu');click('clearSelection');click('manage');at('manage');check(page.locator('[data-action="del:o1"]').is_disabled(),'protected');click('del:s1');click('deleteConfirm');click('cancelDelete');at('manage');check(len(state()['records'])==5,'cancel preserved');click('deleteAll');click('deleteConfirm');click('deleteNow');at('manage');check([x['id'] for x in state()['records']]==['o1'],'only protected remains');click('back');at('records');journeys+=1
        reset();page.evaluate('s.records=[];render()');click('tab:records');check(page.locator('[data-action="export"]').is_disabled(),'empty cannot export');click('import');click('back');at('records');journeys+=1
        check(not errors,'no JS errors');print(json.dumps({'round':n,'viewport':width,'theme':scheme,'font_scale':scale,'journeys':journeys,'clicks':clicks,'checks':checks,'status':'PASS'},ensure_ascii=False),flush=True);page.close()
    browser.close()
