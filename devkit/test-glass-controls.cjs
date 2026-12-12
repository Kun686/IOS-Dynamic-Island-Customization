// Exercise the packaged React entry point with a DOM, without claiming a GPU measurement.
const {createRequire} = require('node:module')
const {JSDOM} = createRequire(require.resolve('../settings-web/package.json'))('jsdom')
const fs = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const {setTimeout: pause} = require('node:timers/promises')
const base = path.resolve(__dirname,'../Resources/GlassSettings')
const dom = new JSDOM(fs.readFileSync(path.join(base,'index.html'),'utf8'), {
  url:'https://local.invalid/index.html',runScripts:'outside-only',pretendToBeVisual:true
})
const {window:w}=dom
const events=[], errors=[]
w.webkit = {messageHandlers:{settings:{postMessage:message=>events.push(message)}}}
w.performance.getEntriesByType = ()=>[]
w.CSS ??= {}
w.CSS.supports = ()=>false
w.CSS.escape ??= name=>String(name).replace(/[^a-z0-9_-]/gi,c=>'\\'+c)
Object.defineProperty(w.HTMLElement.prototype,'offsetWidth',{get(){return 320}})
w.Element.prototype.getAnimations = ()=>[]
w.Element.prototype.setPointerCapture = ()=>{}
w.Element.prototype.releasePointerCapture = ()=>{}
w.Element.prototype.scrollIntoView = ()=>{}
w.matchMedia = ()=>({matches:false, addEventListener(){},removeEventListener(){}})
w.ResizeObserver = w.IntersectionObserver = class {observe(){} unobserve(){} disconnect(){}}
w.HTMLCanvasElement.prototype.getContext = ()=>null
w.addEventListener('error',e=>errors.push(e.message))
w.console.warn = () => {}
const waitFor=async(test, name)=>{
  for (let i=0;i<100;i++) {if(test())return; await pause(10)}
  throw Error(name+' did not occur: '+JSON.stringify(errors))
}
;(async()=>{
  w.eval(fs.readFileSync(path.join(base,'settings.js'),'utf8'))
  await waitFor(()=>events.some(e=>e.event==='ready'),'bridge ready')
  const specs=[
    ['button','检查更新',{}],['switch','显示歌词',{value:false}],['tabs','主题',{choices:['经典黑','液态玻璃'],value:'0'}],
    ['select','停留时长',{choices:['3 秒','5 秒'],value:'1'}],['slider','时间微调',{value:.5,min:-2,max:2,step:.1}],
    ['button','禁用的操作',{disabled:true}],
    ['row','应用通知',{detail:'32 个应用',chevron:true}]
  ]
  const items=specs.map(([type,label,props],i)=>({id:String(i),x:0,y:i*80,w:320,h:75,disabled:false,type,label,...props}))
  let sequence=0, epoch=0
  const publish=()=>w.showSettings({epoch,sequence:++sequence,height:700,items,dark:false,accent:'#277abc'})
  publish()
  const doc=w.document, all=sel=>[...doc.querySelectorAll(sel)]
  await waitFor(()=>all('[data-control]').length===7,'seven controls')
  const box=type=>doc.querySelector('[data-control='+type+']')
  box('button').querySelector('button').click()
  box('switch').querySelector('[role=switch]').click()
  const tabs=box('tabs').querySelectorAll('button')
  tabs[tabs.length-1].click()
  await waitFor(()=>events.some(e=>e.event==='change'&&e.id==='2'&&e.value==='1'),'tab selection')
  assert(events.some(e=>e.event==='press'&&e.id==='0'))
  assert(events.some(e=>e.event==='change'&&e.id==='1'&&e.value===true))
  all('[data-control=button]')[1].querySelector('button').click()
  assert(!events.some(e=>e.event==='press'&&e.id==='5'))
  // A failed HUD toggle reads back exactly the previous value. The token
  // changes even if SwiftUI coalesces the intermediate disabled state.
  items[1]={...items[1],confirmation:1,value:false}
  publish()
  await waitFor(()=>box('switch').querySelector('[role=switch]').getAttribute('aria-checked')==='false','negative HUD readback')
  await waitFor(()=>events.some(e=>e.event==='mounted'&&e.value.sequence===sequence),'committed native hit-map sequence')
  const track=box('slider').querySelector('[class*=cursor-grab]')
  function pointer(target,type,x,y) {
    target.dispatchEvent(new w.PointerEvent(type,{bubbles:true,button:0,pointerId:1,isPrimary:true,clientX:x,clientY:y}))
  }
  const since=(start,id)=>events.slice(start).filter(e=>e.id===id)
  for (const [target,id,initial] of [
    [track,'4','begin'],[box('switch').querySelector('[role=switch]'),'1','contact'],
    [tabs[tabs.length-1],'2','contact'],[box('button').querySelector('button'),'0','contact']
  ]) {
    const start=events.length
    pointer(target,'pointerdown',10,10)
    pointer(target,'pointermove',11,70)
    pointer(target,'pointerup',11,70)
    target.click()
    assert.deepEqual(since(start,id).map(e=>e.event),[initial,'cancel'])
  }
  let start=events.length
  pointer(track,'pointerdown',10,10)
  pointer(track,'pointercancel',10,10)
  assert.deepEqual(since(start,'4').map(e=>e.event),['begin','cancel'])
  start=events.length
  pointer(track,'pointerdown',10,10)
  assert.deepEqual(since(start,'4').map(e=>e.event),['begin'])
  pointer(track,'pointerup',10,10)
  assert.deepEqual(since(start,'4').map(e=>e.event),['begin','change','end'])
  assert(Math.abs(since(start,'4')[1].value+1.9)<1e-9)
  start=events.length
  pointer(track,'pointerdown',10,10)
  pointer(track,'pointermove',240,10)
  pointer(track,'pointerup',240,10)
  const drag=since(start,'4')
  assert.deepEqual(drag.map(e=>e.event),['begin','change','end'])
  assert.equal(drag[1].value,1)
  console.log('320px horizontal drag:',JSON.stringify(drag))
  // UIKit has claimed the scroll, but a late WebKit release can still arrive.
  start=events.length
  pointer(track,'pointerdown',30,10)
  ++epoch
  publish()
  await waitFor(()=>events.some(e=>e.event==='mounted'&&e.value.sequence===sequence),'native scroll epoch')
  pointer(track,'pointerup',30,10)
  assert(since(start,'4').every(e=>e.epoch===0))
  pointer(track,'pointerdown',30,10)
  pointer(track,'pointerup',30,10)
  assert.equal(since(start,'4').at(-1).epoch,1)
  const select = box('select').querySelector('[role=combobox]')
  assert(select.textContent.includes('5 秒'))
  select.click()
  await waitFor(()=>doc.querySelector('[role=option]') && events.some(e=>e.event==='popup'&&e.value===true),'open select')
  doc.querySelector('[role=option]').click()
  await waitFor(()=>events.some(e=>e.id==='3'&&e.event==='change'&&e.value==='0'),'select action')
  await waitFor(()=>events.some(e=>e.event==='popup'&&e.value===false),'close select')
  items[1]={...items[1],value:true,label:'恢复后的开关'}
  publish()
  await waitFor(()=>box('switch').textContent.includes('恢复后的开关'),'changed native state')
  assert.equal(box('switch').querySelector('[role=switch]').getAttribute('aria-checked'),'true')
  const commit=()=>events.findLast(e=>e.event==='mounted').value
  assert.deepEqual([...commit().ids],[]) // Failed rendering never hides native controls.
  doc.head.appendChild(doc.createElement('style')).textContent='.control{position:absolute}'
  const host=box('button').querySelector('[data-glass-host]')
  const proof=(id)=>events.findLast(e=>e.event==='drawn' || e.event==='mounted')?.value.ids.includes(id)
  host.setAttribute('data-glass-ready','')
  await waitFor(()=>proof('0'),'first rendered button')
  assert(!proof('1') && !proof('4'))
  host.removeAttribute('data-glass-ready')
  await waitFor(()=>!proof('0'),'lost button drawing')
  // 一行玻璃画的也是官方 GlassButton：它要跟着同一个就绪标记走，撤销后立刻交还原生。
  // 以前 row 掉进读画布中心那条路，会缓存 200 ms，而且这一页没有开关 / 滑杆时根本没有周期复查，
  // 这一行就会一直占着显示和点击（审查 #647 阻塞 2）
  const rowHost=box('row').querySelector('[data-glass-host]')
  assert(rowHost,'the glass row renders an official glass host')
  rowHost.setAttribute('data-glass-ready','')
  await waitFor(()=>proof('6'),'glass row first paint')
  rowHost.removeAttribute('data-glass-ready')
  await waitFor(()=>!proof('6'),'glass row hands the row back at once')
  assert(box('row').textContent.includes('应用通知') && box('row').textContent.includes('32 个应用'))
  publish()
  await waitFor(()=>commit().sequence===sequence,'new commit')
  // jsdom has no layout or compositor. Model the official resting track with
  // opaque ink only on the rail; the canvas centre is in its transparent margin.
  function restingTrack(type, scale, railHeight, inkY) {
    const row = box(type), canvas = row.querySelector('canvas'), rail = canvas.parentElement
    const rect=(left,top,width,height)=>({left,top,width,height,right:left+width,bottom:top+height})
    const railBox = rect(32.5,125.25,parseFloat(rail.style.width)||320,parseFloat(rail.style.height))
    const canvasBox = rect(railBox.left+parseFloat(canvas.style.left),railBox.top+parseFloat(canvas.style.top),
      parseFloat(canvas.style.width),parseFloat(canvas.style.height))
    assert(railBox.height>0 && canvasBox.width>0 && canvasBox.height>0)
    row.getBoundingClientRect=()=>railBox
    rail.getBoundingClientRect=()=>railBox
    canvas.getBoundingClientRect=()=>canvasBox
    canvas.width=Math.round(canvasBox.width*scale)
    canvas.height=Math.round(canvasBox.height*scale)
    const middleOfInk=canvas.height*inkY
    const alpha=new Uint8Array(canvas.width*canvas.height)
    function draw(on) {
      alpha.fill(0)
      if (!on) return
      const half=Math.max(1,railHeight*scale/2)
      for(let y=Math.ceil(middleOfInk-half);y<middleOfInk+half;y++){
        const start=y*canvas.width+Math.floor(canvas.width*.45)
        alpha.fill(255,start,start+Math.ceil(canvas.width*.1))
      }
    }
    canvas.getContext=()=>({getImageData:(x,y)=>({data:[0,0,0,alpha[y*canvas.width+x]]})})
    draw(true)
    assert.equal(alpha[(canvas.height>>1)*canvas.width+(canvas.width>>1)],0)
    return draw
  }
  w.showSettings({sequence:++sequence,height:700,items:[items[1],items[4]],dark:false,accent:'#277abc'})
  await waitFor(()=>commit().sequence===sequence,'controls-only viewport')
  const drawSwitch=restingTrack('switch',2,28,80/240)
  const drawSlider=restingTrack('slider',3,12,80/300)
  const startRest=events.length
  await waitFor(()=>proof('1') && proof('4'),'resting switch and slider first paint')
  await pause(2100)
  assert(!events.slice(startRest).some(e=>e.event==='paintTimeout'))
  drawSwitch(false)
  await waitFor(()=>!proof('1') && proof('4'),'cleared switch next to a painted slider')
  drawSlider(false)
  await waitFor(()=>!proof('1') && !proof('4'),'both canvases cleared without resizing')
  w.showSettings({sequence:++sequence,height:700,items:[items[1],items[4]],dark:false,accent:'#277abc'})
  await waitFor(()=>commit().sequence===sequence,'commit while pixels are missing')
  await pause(2100)
  assert(events.some(e=>e.event==='paintTimeout' && e.value.sequence===sequence && e.value.type==='switch'))
  drawSwitch(true)
  drawSlider(true)
  await waitFor(()=>proof('1') && proof('4'),'resting rails redrawn without a new layout')
  assert(events.some(e=>e.event==='paintRestored' && e.value===sequence))
  console.log('Resting switch @2x and slider @3x: transparent canvas centres, both tracks acquired, no paint timeout, independent clear and repaint passed')
  w.showSettings({sequence:++sequence,height:700,items:[],dark:false,accent:'#277abc'})
  await waitFor(()=>commit().sequence===sequence && commit().ids.length===0,'empty committed viewport')
  assert.deepEqual(errors,[])
  console.log('Packaged controls passed: native actions, rejected HUD toggle, hit map, vertical scroll without changes on four control types, pointer cancellation, tap-to-seek, horizontal drag, stale epoch, menu selection, disabled state, empty viewport, per-row first paint and lost paint, glass row follows the official ready flag')
})().catch(e=>{console.error(e);process.exitCode=1}).finally(()=>w.close())
