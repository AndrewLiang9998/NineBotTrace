#!/usr/bin/env python3
"""Real DOM/CSS interactions; no Apple device or BLE is simulated by these tests."""
from pathlib import Path
import json, shutil, argparse
from playwright.sync_api import sync_playwright
R=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser(); p.add_argument('--output',type=Path); args=p.parse_args()
HTML=(R/'Documentation/preview/index.html').read_text()
with sync_playwright() as pw:
    binary=shutil.which('chromium') or shutil.which('chromium-browser')
    browser=pw.chromium.launch(executable_path=binary,args=['--no-sandbox']) if binary else pw.chromium.launch()
    for i,(w,scheme,scale,reduced) in enumerate([(390,'light',1,False),(320,'dark',1,False),(430,'light',1.5,False),(375,'dark',1.25,False),(390,'dark',1.75,True)],1):
        page=browser.new_page(viewport={'width':w,'height':844},color_scheme=scheme,reduced_motion='reduce' if reduced else 'no-preference')
        errors=[]; page.on('pageerror',lambda e:errors.append(str(e)));page.set_content(HTML);page.evaluate(f"document.documentElement.style.fontSize='{16*scale}px';window.demoDelayScale=3")
        checks=0
        def ck(x,msg):
            global checks
            assert x,msg;checks+=1
        def click(a): page.locator(f'[data-action="{a}"]').first.click()
        def snap(name):
            if i==1 and args.output:
                args.output.mkdir(parents=True,exist_ok=True);page.screenshot(path=str(args.output/f'{name}.png'),full_page=True)
        b=page.locator('[data-action="link"]'); b.scroll_into_view_if_needed();box=b.bounding_box();page.mouse.move(box['x']+box['width']/2,box['y']+box['height']/2);page.mouse.down();page.wait_for_timeout(200)
        ck(b.evaluate('e=>getComputedStyle(e).transform') == ('none' if reduced else 'matrix(0.975, 0, 0, 0.975, 0, 0)'), 'touch down has visual response or reduced-motion static response')
        page.mouse.up();ck(page.evaluate("s.page==='choose'"),'press triggers one navigation')
        click('chooseCar');click('authorize');ck(page.locator('.stage-dots .done').count()==3,'link stages use simulated state')
        ck(page.locator('.motion-orb.live').evaluate("e=>getComputedStyle(e,'::after').animationName")==('none' if reduced else 'orbit'),'scan ring animation')
        snap('connection-motion');click('p');ck(page.locator('.stage-dots .done').count()==4,'auth stage')
        click('authDone');ck(page.locator('.motion-orb.ok').count()==1,'completion after simulated auth');ck(page.locator('.motion-orb.ok path').evaluate('e=>getComputedStyle(e).animationName')==('none' if reduced else 'checkDraw'),'success stroke animation')
        snap('connection-ready');click('saveLink');ck(page.locator('.motion-orb.ok').count()==1,'export state')
        click('reset');click('keys');page.wait_for_function("s.keyPhase==='press'")
        ck(page.locator('.cue.live').count()==1,'press cue visible');ck(page.locator('.cue.live').evaluate('e=>getComputedStyle(e).animationName')==('none' if reduced else 'cuePulse'),'breathing policy');
        ck(page.evaluate('s.keyHits===0'),'zero callbacks initially');page.evaluate('document.activeElement?.blur()');page.keyboard.press('Space')
        ck(page.evaluate('s.keyHits===1'),'keyboard simulation produces single candidate');ck(page.locator('.key-hint').inner_text().startswith('本组模拟候选回调 1 条'),'candidate status changes');ck(page.locator('.key-hint').evaluate('e=>getComputedStyle(e).animationName')==('none' if reduced else 'hitFlash'),'callback animation')
        snap('keys-motion');click('keyPause');ck(page.locator('.cue.live').count()==0,'pause stops animation');before=page.evaluate('[s.keys,s.keyHits,s.keyAttempt,s.keyPhase]');page.evaluate('document.activeElement?.blur()');page.keyboard.press('Space');page.wait_for_timeout(250);ck(before==page.evaluate('[s.keys,s.keyHits,s.keyAttempt,s.keyPhase]'),'pause does not collect or advance')
        click('keyPartial');ck(page.evaluate("s.page==='finished'"),'partial saved in simulated state');ck(page.locator('.motion-orb.ok').count()==1,'saved indicator');ck(page.evaluate('document.documentElement.scrollWidth <= innerWidth+1'),'no horizontal overflow');ck(not errors, f'JS errors: {errors}')
        print(json.dumps({'round':i,'viewport':w,'theme':scheme,'font_scale':scale,'reduced_motion':reduced,'checks':checks,'status':'PASS'},ensure_ascii=False),flush=True);page.close()
    browser.close()
