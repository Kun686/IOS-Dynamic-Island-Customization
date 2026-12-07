import React, {useEffect, useLayoutEffect, useRef, useState} from 'react'
import {createRoot} from 'react-dom/client'
import {getGlassEngine} from './components/liquid-glass/engine'
import {GlassButton} from './components/liquid-glass/glass-button'
import {GlassSelect} from './components/liquid-glass/glass-select'
import {GlassTabs} from './components/liquid-glass/glass-tabs'
import {Switch} from './components/liquid-glass/controls/Switch'
import {RangeSlider} from './components/liquid-glass/controls/RangeSlider'

type Item = {
  id: string; type: 'button'|'tabs'|'select'|'switch'|'slider'|'row'; label: string
  x: number; y: number; w: number; h: number; disabled: boolean; value?: string | number | boolean
  choices?: string[]; min?: number; max?: number; step?: number; detail?: string
  tint?: string; icon?: string; compact?: boolean; confirmation?: number
  displayValue?: string
  // 一行（进入下一页 / 取色 / 单选 / 渐变色块）：左右分开排
  caption?: string; swatch?: string; chevron?: boolean; check?: boolean; gradient?: string[]; clear?: boolean
  iconFill?: string
}
type Page = {epoch?: number; sequence?: number; height: number; items: Item[]; dark: boolean; accent: string; surface?: string}
declare global {
  interface Window {
    showSettings: (page: Page) => void
    webkit?: {messageHandlers: {settings: {postMessage: (message: {event: string; id: string; epoch: number; value: unknown})=>void}}}
  }
}

let epoch = 0
const post = (event: string, id = '', value: unknown = null, inputEpoch = epoch) =>
  window.webkit?.messageHandlers.settings.postMessage({event,id,value,epoch:inputEpoch})

function Control({item, accent}: {item: Item; accent: string}) {
  const {id, type, label, value, disabled} = item
  // The surrounding UIScrollView owns vertical intent; the kit still owns
  // the lens, tap-to-seek and horizontal dragging. Delay a track-down value
  // until the first horizontal movement or a confirmed tap.
  const finger = useRef<{pointer:number; x:number; y:number; axis?:'x'|'y'; candidate?:unknown} | null>(null)
  const inputEpoch = useRef(epoch)
  const send = (event:string, value:unknown=null) => post(event,id,value,inputEpoch.current)
  const cancelled = useRef(false)
  const change = (next: unknown) => {
    if (disabled || cancelled.current) return
    const touch = finger.current
    if(type==='slider' && touch && !touch.axis) { touch.candidate=next; return }
    send('change',next)
  }
  const down = (e:React.PointerEvent) => {
    if (e.button !== 0 || !e.isPrimary || finger.current) return
    inputEpoch.current=epoch
    cancelled.current=false
    finger.current={pointer:e.pointerId,x:e.clientX,y:e.clientY}
    send(type==='slider'?'begin':'contact')
  }
  const cancel = (e:React.PointerEvent) => {
    if (finger.current?.pointer !== e.pointerId) return
    cancelled.current=true
    finger.current=null
    send('cancel')
  }
  const move = (e:React.PointerEvent) => {
    const touch=finger.current
    if(!touch || touch.pointer!==e.pointerId || touch.axis) return
    const dx=Math.abs(e.clientX-touch.x), dy=Math.abs(e.clientY-touch.y)
    if(Math.max(dx,dy)<5) return
    touch.axis=dx>dy?'x':'y'
    if(touch.axis==='y') cancel(e)
  }
  const up = (e:React.PointerEvent) => {
    const touch=finger.current
    if(!touch || touch.pointer!==e.pointerId) return
    if(type==='slider') {
      if(!touch.axis && touch.candidate!==undefined) send('change',touch.candidate)
      send('end')
    }
    finger.current=null
  }
  const options = item.choices?.map((label,i) => ({label,value:String(i)})) ?? []
  const [pending, setPending] = useState(value)
  useEffect(() => setPending(value), [value])
  let body
  if (type === 'tabs') {
    body = <GlassTabs aria-label={label} options={options} value={String(pending)} className="max-w-full"
      onValueChange={v => {setPending(v); change(v)}} />
  } else if (type === 'select') {
    body = <GlassSelect label={label} options={options} value={String(pending)} disabled={disabled}
      className="w-full!" onValueChange={v => {if(v !== null) {setPending(v); change(v)}}}/>
  } else if (type === 'switch') {
    body = <Switch checked={value === true} onChange={change} label={label} disabled={disabled} color={accent}/>
  } else if (type === 'slider') {
    body = <div className="w-full">
      <RangeSlider value={Number(value)} label={label} min={item.min} max={item.max}
        step={item.step} startIcon="none" endIcon="none" showValue={false} color={accent} onChange={change}/>
    </div>
  } else if (type === 'row') {
    // 能按的一行也是玻璃（SKILL.md 的 Press：一个长成玻璃按钮样子的跳转链接）。
    // 内容按 layout.md 的“标题贴行首、取值贴行尾”排，不居中。
    // 有渐变时用 clear 玻璃盖在渐变上——clear 玻璃需要有东西可折射。
    const icon = item.icon && <img src={item.icon} alt="" className="row-icon"
      style={{backgroundColor:item.iconFill || undefined}}/>
    body = <>
      {item.gradient && <span className="row-bed" aria-hidden="true"
        style={{backgroundImage:`linear-gradient(90deg, ${item.gradient.join(', ')})`}}/>}
      <GlassButton material={item.clear ? 'clear' : 'tinted'} disabled={disabled} size="lg"
        className={(item.clear ? '' : 'glass-row ')+'w-full min-w-0'}
        aria-label={label} aria-pressed={item.check} onClick={()=>{if(!cancelled.current)send('press')}}>
        <span className="row-body">
          {icon}
          <span className="row-titles">
            <span className="row-title">{label}</span>
            {item.caption && <small className="row-caption">{item.caption}</small>}
          </span>
          <span className="row-gap"/>
          {item.detail && <small className="row-detail">{item.detail}</small>}
          {item.swatch && <i className="row-swatch" style={{backgroundColor:item.swatch}}/>}
          {item.check !== undefined && <span className="row-check" style={{opacity:item.check?1:0}}>✓</span>}
          {item.chevron && <span className="row-chevron" aria-hidden="true">›</span>}
        </span>
      </GlassButton>
    </>
  } else {
    // 参考仓库：动作按钮是 tinted 玻璃加一个底色（clear 玻璃铺在一块纯色面板上只会是一颗灰药丸）
    const rgb = /^#([a-f0-9]{6})$/i.exec(item.tint || '')?.[1]
    const channels = rgb && [0,2,4].map(i=>parseInt(rgb.slice(i,i+2),16)/255).map(x=>x<=.04045?x/12.92:((x+.055)/1.055)**2.4)
    const textColor = channels && (.2126*channels[0]+.7152*channels[1]+.0722*channels[2]>.179?'#101318':'#fff')
    const icon = item.icon && <img src={item.icon} alt="" className="size-5 object-contain"/>
    body = <GlassButton material="tinted" disabled={disabled} size={item.compact ? 'md' : 'lg'}
      className="glass-action w-full min-w-0" style={{backgroundColor:item.tint || undefined,color:textColor || undefined}}
      aria-label={label} onClick={()=>{if(!cancelled.current)send('press')}}>
      <span className="flex min-w-0 w-full items-center justify-center gap-2">{icon}
        <span className="min-w-0 truncate">{label}</span>
      </span>
    </GlassButton>
  }
  return <div onPointerDownCapture={down} onPointerMoveCapture={move} onPointerUp={up}
    onPointerCancelCapture={cancel} onLostPointerCapture={cancel}
    onClickCapture={e=>{if(cancelled.current) {e.preventDefault();e.stopPropagation()}}}
    onKeyDownCapture={()=>{inputEpoch.current=epoch;cancelled.current=false}}
    data-row={id} data-control={type} className={'control'+(item.compact?' compact':'')}
    style={{left:item.x,top:item.y,width:item.w,height:item.h}}
    ref={el=>{if(el) {el.inert=disabled; el.setAttribute('aria-disabled',String(disabled))}}}>
    {body}
  </div>
}

// Switch and RangeSlider composite their WebGL result into a per-row 2D
// canvas. Runtime creation alone does not mean this instance drew a frame.
const samples = new WeakMap<HTMLCanvasElement,{size:string; at:number; painted:boolean}>()
function rowPainted(row:HTMLElement):boolean {
  if (!row.isConnected || getComputedStyle(row).position!=='absolute' || row.offsetWidth<=0) return false
  const type = row.dataset.control
  // row 画的也是官方 GlassButton：和 button 一样看它自己的就绪标记。
  // 读画布中心那条路会缓存 200 ms，标记被撤销后这一行还会继续占着显示和点击（审查 #647 阻塞 2）
  if (type==='button' || type==='select' || type==='row') return !!row.querySelector('[data-glass-host][data-glass-ready]')
  try {
    if (type==='tabs') {
      // The official lens is hidden at rest. Its resting selection is a DOM pill.
      const pill = row.querySelector('[data-glass-highlight]')?.getBoundingClientRect()
      return !!pill && pill.width>0 && pill.height>0 && !!getGlassEngine()
    }
    const canvas = row.querySelector('canvas')
    if (!canvas || !canvas.width || !canvas.height) return false
    const box = row.getBoundingClientRect()
    if (box.bottom<=0 || box.top>=window.innerHeight) return false
    // Both upstream canvases are positioned inside their track, with extra
    // room beneath it for the moving lens and shadow. Read the resting rail
    // in backing-store pixels, including fractional CSS sizes and Retina scale.
    const track = canvas.parentElement?.getBoundingClientRect()
    const surface = canvas.getBoundingClientRect()
    if (!track || track.width<=0 || track.height<=0 || surface.width<=0 || surface.height<=0) return false
    const x = Math.floor((track.left + track.width/2 - surface.left) * canvas.width / surface.width)
    const y = Math.floor((track.top + track.height/2 - surface.top) * canvas.height / surface.height)
    if (x<0 || y<0 || x>=canvas.width || y>=canvas.height) return false
    const size = [canvas.width,canvas.height,x,y].join('/')
    const now = performance.now()
    const sample = samples.get(canvas)
    if (sample?.size===size && now-sample.at<200) return sample.painted
    const ctx = canvas.getContext('2d')
    const painted = !!ctx?.getImageData(x,y,1,1).data[3]
    samples.set(canvas,{size,at:now,painted})
    return painted
  } catch { return false }
}

function Settings() {
  const [page,setPage] = useState<Page>({height:0,items:[],dark:false,accent:'#3278bc'})
  const paintWarning = useRef(false)
  useLayoutEffect(()=>{
    window.showSettings = setPage
    post('ready')
    const doc = document
    let open = false
    const updatePopup = () => {
      const trigger = doc.querySelector('[aria-haspopup=listbox][aria-expanded=true],[role=combobox][aria-expanded=true]')
      const expanded = !!trigger
      if (expanded !== open) { open = expanded; post('popup',trigger?.closest<HTMLElement>('[data-row]')?.dataset.row ?? '',expanded) }
    }
    const observer = new MutationObserver(updatePopup)
    observer.observe(document.body,{childList:true,subtree:true,attributes:true,attributeFilter:['aria-expanded','hidden','data-open']})
    return ()=>observer.disconnect()
  },[])
  useLayoutEffect(()=>{
    document.documentElement.classList.toggle('dark',page.dark)
    document.documentElement.dataset.theme = page.dark?'dark':'light'
    document.documentElement.style.setProperty('--glass-surface',page.surface || (page.dark?'#1c1c1e':'#ffffff'))
  },[page.dark,page.surface])
  const needsCanvas = page.items.some(item=>item.type==='switch' || item.type==='slider')
  useEffect(()=>{
    if (!needsCanvas) return
    let current = true
    import('./components/liquid-glass/controls/glass/runtime').then(({getGlassRuntime})=>getGlassRuntime())
      .catch(()=>{if(current) post('rendererFailure')})
    return ()=>{current=false}
  },[needsCanvas])
  useLayoutEffect(()=>{
    epoch=page.epoch ?? 0
    if (page.sequence === undefined) return
    const sequence = page.sequence
    const rows = [...document.querySelectorAll<HTMLElement>('[data-row]')]
    const confirmedRows = () => rows.filter(row=>{
      const ok = rowPainted(row)
      row.toggleAttribute('data-painted',ok)
      return ok
    }).map(row=>row.dataset.row!)
    const ids = confirmedRows()
    let last = JSON.stringify(ids)
    const missingVisibleRow = () => rows.find(row=>{
      const box = row.getBoundingClientRect()
      return box.width>0 && box.bottom>0 && box.top<window.innerHeight && !row.hasAttribute('data-painted')
    })
    function check() {
      if (document.visibilityState === 'hidden') return
      const ids = confirmedRows()
      const signature = JSON.stringify(ids)
      if (signature !== last) {
        last = signature
        post('drawn','',{sequence,ids})
      }
      if (paintWarning.current && !missingVisibleRow()) {
        paintWarning.current = false
        post('paintRestored','',sequence)
      }
    }
    post('mounted','',{sequence,ids})
    // The shared GPU context can be lost off-DOM. Recheck visible output even
    // if its dimensions and the React props never change.
    const monitor = needsCanvas ? setInterval(check,750) : undefined
    let afterWake: ReturnType<typeof setTimeout>
    const visible = new IntersectionObserver(()=>{
      check()
      clearTimeout(afterWake)
      afterWake = setTimeout(check,250)
    })
    const sizes = new ResizeObserver(check)
    for (const row of rows) { visible.observe(row); sizes.observe(row) }
    const changes = new MutationObserver(check)
    changes.observe(document.body,{subtree:true,attributes:true,attributeFilter:['data-glass-ready']})
    const timers = [50,200,750].map(ms=>setTimeout(check,ms))
    timers.push(setTimeout(()=>{
      check()
      if (document.visibilityState==='hidden') return
      const missing = missingVisibleRow()
      if (missing) {
        paintWarning.current = true
        post('paintTimeout','',{sequence,type:missing.dataset.control})
      }
    },2000))
    document.addEventListener('visibilitychange',check)
    return ()=>{
      clearInterval(monitor)
      clearTimeout(afterWake)
      timers.forEach(clearTimeout)
      visible.disconnect(); sizes.disconnect(); changes.disconnect()
      document.removeEventListener('visibilitychange',check)
    }
  },[page])
  return <main style={{height:page.height}}>{page.items.map(item=>
    <Control key={item.id+'/'+(item.confirmation ?? 0)} item={item} accent={page.accent}/>)}</main>
}
createRoot(document.getElementById('root')!).render(<Settings/>)
