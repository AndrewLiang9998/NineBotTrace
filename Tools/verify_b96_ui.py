#!/usr/bin/env python3
"""B96 synthetic browser UI journeys and layout/reentrancy stress (not iOS XCTest).
Requires Python Playwright and Chromium. No vehicle or network connection.
Usage: python3 Tools/verify_b96_ui.py --output build/ui-verification
"""
import argparse, json, time, os
from pathlib import Path
from playwright.sync_api import sync_playwright
ROOT = Path(__file__).resolve().parents[1]
URL = (ROOT/'Documentation/preview/index.html').as_uri()

def click(page, action, *, force=False):
    # These are real Chromium element interactions, not direct reducer calls.
    selector=f'[data-action="{action}"]'
    target=page.locator(selector).first
    if target.locator('xpath=ancestor::details[not(@open)]').count():
        target.locator('xpath=ancestor::details[not(@open)]').first.locator('summary').click()
    target.click(force=force,timeout=5000)

def heading(page, expected):
    actual=page.locator('main h1').inner_text()
    assert actual==expected,(actual,expected)

def state(page):
    # Read only simulation state for invariants; drive transitions by clicking.
    return page.evaluate('JSON.parse(JSON.stringify(s))')

def start(page):
    click(page,'saved'); heading(page,'停车准备')
    click(page,'park'); heading(page,'自动测速测试')
    click(page,'benchmarkDone'); heading(page,'准备骑行测试')
    click(page,'ride'); heading(page,'正在采集')

def shot(page,root,name):
    # Remove simulator-only controls from documentation screenshots, keeping demo banner.
    page.add_style_tag(content='#lab{display:none!important}')
    page.screenshot(path=str(root/f'{name}.png'),full_page=True,animations='disabled')
    page.locator('style').last.evaluate('(e)=>e.remove()')

def newpage(browser, width=390, height=844, scheme='light', reduced='reduce'):
    p=browser.new_page(viewport={'width':width,'height':height},device_scale_factor=2,color_scheme=scheme,reduced_motion=reduced)
    p.set_content((ROOT/'Documentation/preview/index.html').read_text(encoding='utf-8'),wait_until='load');return p

def layout_check(page):
    result=page.evaluate('''() => ({width:innerWidth,scroll:document.documentElement.scrollWidth,
      controls:[...document.querySelectorAll('main button,.actionbar button,.head button,.tabs button,main summary')].filter(e=>e.getClientRects().length).map(e=>({text:e.innerText, width:e.getBoundingClientRect().width, height:e.getBoundingClientRect().height, left:e.getBoundingClientRect().left,right:e.getBoundingClientRect().right}))})''')
    assert result['scroll']<=result['width']+1,result
    for e in result['controls']:
        assert e['height']>=43.5 and e['width']>=43.5,e
        assert e['left']>=-1 and e['right']<=result['width']+1,e
    return len(result['controls'])

def main_run(output):
    output.mkdir(parents=True,exist_ok=True); images=ROOT/'Documentation/images/b96';images.mkdir(parents=True,exist_ok=True)
    results=[]
    with sync_playwright() as pw:
        browser=pw.chromium.launch(executable_path=os.getenv('CHROMIUM_PATH','/usr/bin/chromium'),headless=True,args=['--no-sandbox','--disable-dev-shm-usage'])
        # Journey 1: new owner, actual explicit authorization path, default ride, confirmed export.
        p=newpage(browser); errors=[];p.on('pageerror',lambda e:errors.append(str(e)))
        heading(p,'车辆采集'); shot(p,images,'home'); click(p,'help');heading(p,'选择你的采集目标');click(p,'home');
        click(p,'speed'); heading(p,'选择你的车辆');click(p,'select');heading(p,'确认车型');click(p,'confirmProfile');heading(p,'首次授权');click(p,'authorize');heading(p,'按下 P 键');click(p,'press');heading(p,'停车准备');shot(p,images,'ready');click(p,'park');heading(p,'自动测速测试');click(p,'benchmarkDone');heading(p,'准备骑行测试');assert state(p)['duration']==180;shot(p,images,'duration');click(p,'ride');heading(p,'正在采集');assert not p.locator('#advanced').get_attribute('open');click(p,'tick');shot(p,images,'ride');click(p,'complete');heading(p,'证据包已就绪');shot(p,images,'result');click(p,'export');assert p.locator('#dialog').is_visible();click(p,'exportDone');assert '模拟存储完成' in p.locator('#notice').inner_text();click(p,'records');assert len(state(p)['records'])==1;assert state(p)['records'][0]['raw'];assert not errors,errors;p.close();results.append({'journey':1,'status':'PASS','scope':'first authorization → stationary → 3min ride → local save/export → records'})
        # Journey 2: existing credential, permission gap, 30-min, reconnect then phone-only, cancelled early stop, partial export.
        p=newpage(browser,scheme='dark');click(p,'saved');heading(p,'停车准备');click(p,'denyGPS');click(p,'park');heading(p,'需要检查传感器');click(p,'partial');heading(p,'自动测速测试');click(p,'benchmarkDone');click(p,'duration:1800');assert state(p)['duration']==1800;click(p,'ride');heading(p,'正在采集');click(p,'disconnect');assert p.locator('#live-speed').inner_text()=='—';click(p,'recover');assert p.locator('#live-speed').inner_text()=='32.6';click(p,'phoneOnly');assert p.locator('#live-speed').inner_text()=='—';click(p,'stop');click(p,'cancelEnd');heading(p,'正在采集');click(p,'stop');click(p,'endConfirmed');heading(p,'证据已保存 · 部分待复核');click(p,'export');click(p,'cancel');assert '已取消' in p.locator('#notice').inner_text();click(p,'export');click(p,'exportDone');click(p,'records');assert len(state(p)['records'])==1 and not state(p)['records'][0]['complete'];p.close();results.append({'journey':2,'status':'PASS','scope':'credential reuse → partial permissions → 30min → reconnect/phone-only → parked stop → cancel/re-export'})
        # Journey 3: long duration, ZIP failure, new connection independent of original; rebuild record; handlebar path.
        p=newpage(browser);click(p,'saved');click(p,'park');click(p,'benchmarkDone');click(p,'duration:7200');click(p,'ride');assert state(p)['remaining']==7200;click(p,'zipFail');heading(p,'需要处理');assert state(p)['records'][0]['raw'] and not state(p)['records'][0]['zip'];click(p,'new');heading(p,'停车准备');assert len(state(p)['records'])==1;click(p,'home');click(p,'records');click(p,'record:1');assert state(p)['records'][0]['zip'];click(p,'export');click(p,'exportDone');click(p,'home');click(p,'keys');click(p,'keyNext');click(p,'keyNext');click(p,'keyNext');heading(p,'记录');assert len(state(p)['records'])==2 and state(p)['records'][1]['kind']=='车把采集';p.close();results.append({'journey':3,'status':'PASS','scope':'120min choice → ZIP failure → independent new connection → records rebuild → handlebar save'})
        # UI stress 1: all critical screens in width/theme/font matrix.
        checked=0;controls=0;start_time=time.monotonic()
        for width in (320,375,430):
            for scheme in ('light','dark'):
                for scale in (1.0,1.65,2.0):
                    p=newpage(browser,width=width,scheme=scheme);p.add_style_tag(content=f'html{{font-size:{scale*100}%}}');
                    controls+=layout_check(p);checked+=1
                    click(p,'saved');controls+=layout_check(p);checked+=1
                    click(p,'park');click(p,'benchmarkDone');controls+=layout_check(p);checked+=1
                    click(p,'duration:7200');click(p,'ride');controls+=layout_check(p);checked+=1
                    p.locator('#advanced summary').click();controls+=layout_check(p);checked+=1
                    click(p,'disconnect');controls+=layout_check(p);checked+=1
                    click(p,'quota');controls+=layout_check(p);checked+=1
                    p.close()
        results.append({'stress':1,'status':'PASS','scope':'Chromium simulated widths / font scales / themes, no horizontal clipping; visible control hit regions >=44px','screen_checks':checked,'control_checks':controls,'seconds':round(time.monotonic()-start_time,2)})
        # UI stress 2: event storms via DOM event dispatch (not actual elapsed riding).
        p=newpage(browser);start(p);start_time=time.monotonic();
        # Lab actions are genuine DOM buttons. Dispatch is deliberately synchronous to stress transitions.
        outcome=p.evaluate('''() => {const fire=(a,n=1)=>{for(let i=0;i<n;i++){const b=document.querySelector(`[data-action="${a}"]`);if(b)b.dispatchEvent(new MouseEvent('click',{bubbles:true}));}};let checks=0;for(let i=0;i<200;i++){fire('disconnect',4);fire('recover',4);if(s.vehicle!=='receiving')throw Error('reconnect');checks++;}fire('complete',20);if(s.records.length!==1)throw Error('duplicate finish');checks++;fire('export',5);fire('cancel',5);if(!s.records[0].raw)throw Error('cancel lost originals');checks++;fire('new',3);fire('park',5);fire('benchmarkDone',5);fire('ride',5);fire('zipFail',20);if(s.records.length!==2||s.records[1].zip)throw Error('ZIP failure');checks++;fire('retryZip',10);if(s.records.length!==2||!s.records[1].zip)throw Error('retry duplicate');checks++;return {checks,records:s.records.length};}''')
        p.close();results.append({'stress':2,'status':'PASS','scope':'rapid repeated DOM events, 200 loss/recover cycles and duplicate finish/export/retry','assertions':outcome['checks'],'records':outcome['records'],'seconds':round(time.monotonic()-start_time,2)})
        browser.close()
    (output/'results.json').write_text(json.dumps(results,ensure_ascii=False,indent=2)+'\n');print(json.dumps(results,ensure_ascii=False,indent=2))
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--output',type=Path,default=ROOT/'build/ui-verification');main_run(parser.parse_args().output)
