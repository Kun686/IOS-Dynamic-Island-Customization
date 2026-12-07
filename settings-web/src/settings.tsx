import React, {useEffect, useLayoutEffect, useRef, useState} from 'react'
import {createRoot} from 'react-dom/client'
import {GlassButton} from './components/liquid-glass/glass-button'
import {GlassSelect} from './components/liquid-glass/glass-select'
import {GlassTabs} from './components/liquid-glass/glass-tabs'
import {Switch} from './components/liquid-glass/controls/Switch'
import {RangeSlider} from './components/liquid-glass/controls/RangeSlider'

type Item = {
  id: string; type: 'button'|'tabs'|'select'|'switch'|'slider'; label: string
  x: number; y: number; w: number; h: number; disabled: boolean; value?: string | number | boolean
  choices?: string[]; min?: number; max?: number; step?: number; detail?: string
  tint?: string; icon?: string; compact?: boolean; selected?: boolean; navigation?: boolean; confirmation?: number
  drawingUnavailable?: boolean; displayValue?: string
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
  if (item.drawingUnavailable) {
    const status = type==='switch' ? (value ? '开' : '关') : item.displayValue ?? String(value)
    body = <span role="status">{item.compact ? status : label+' · '+status}（绘图不可用）</span>
  } else if (type === 'tabs') {
    body = <GlassTabs aria-label={label} options={options} value={String(pending)} className="max-w-full"
      onValueChange={v => {setPending(v); change(v)}} />
  } else if (type === 'select') {
    body = <GlassSelect label={label} options={options} value={String(pending)} disabled={disabled}
      className="w-full!" onValueChange={v => {if(v !== null) {setPending(v); change(v)}}}/>
  } else if (type === 'switch') {
    body = <Switch checked={value === true} onChange={change} label={label} disabled={disabled}
      labelSide="left" color={accent}/>
  } else if (type === 'slider') {
    body = <div className="w-full">
      <RangeSlider value={Number(value)} label={label} min={item.min} max={item.max}
        step={item.step} startIcon="none" endIcon="none" showValue={false} color={accent} onChange={change}/>
    </div>
  } else {
    const clear = item.navigation && !item.tint
    const rgb = /^#([a-f0-9]{6})$/i.exec(item.tint || '')?.[1]
    const channels = rgb && [0,2,4].map(i=>parseInt(rgb.slice(i,i+2),16)/255).map(x=>x<=.04045?x/12.92:((x+.055)/1.055)**2.4)
    const textColor = channels && (.2126*channels[0]+.7152*channels[1]+.0722*channels[2]>.179?'#101318':'#fff')
    const icon = item.icon && <img src={item.icon} alt="" className="size-5 object-contain"/>
    body = <GlassButton material={clear ? "clear" : "tinted"} disabled={disabled} size={item.compact ? 'sm' : 'md'}
      className={(clear ? "" : "glass-action ")+"w-full min-w-0"} style={{backgroundColor:item.tint || undefined,color:textColor || undefined}}
      aria-label={label} aria-pressed={item.selected} onClick={()=>{if(!cancelled.current)send('press')}}>
      <span className="flex min-w-0 w-full items-center justify-center gap-2">{icon}
        <span className="min-w-0 truncate">{label}</span>
        {item.detail && <small className="min-w-0 truncate">{item.detail}</small>}
        {item.navigation && <span aria-hidden="true">›</span>}
      </span>
    </GlassButton>
  }
  return <div onPointerDownCapture={down} onPointerMoveCapture={move} onPointerUp={up}
    onPointerCancelCapture={cancel} onLostPointerCapture={cancel}
    onClickCapture={e=>{if(cancelled.current) {e.preventDefault();e.stopPropagation()}}}
    onKeyDownCapture={()=>{inputEpoch.current=epoch;cancelled.current=false}}
    data-control={type} className={'control'+(item.compact?' compact':'')+(item.navigation?' navigation':'')}
    style={{left:item.x,top:item.y,width:item.w,height:item.h}}
    ref={el=>{if(el) {el.inert=disabled; el.setAttribute('aria-disabled',String(disabled))}}}>
    {body}
  </div>
}

function Settings() {
  const [page,setPage] = useState<Page>({height:0,items:[],dark:false,accent:'#3278bc'})
  useLayoutEffect(()=>{
    window.showSettings = setPage
    post('ready')
    const doc = document
    let open = false
    const updatePopup = () => {
      const expanded = !!doc.querySelector('[aria-haspopup=listbox][aria-expanded=true],[role=combobox][aria-expanded=true]')
      if (expanded !== open) { open = expanded; post('popup','',expanded) }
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
    if(page.items.length) post('mounted','',page.sequence)
  },[page])
  // A React commit establishes the hit map. Only the upstream renderer sets
  // data-glass-ready, after drawing the button's first glass frame.
  useEffect(()=>{
    let verified: boolean | undefined
    let initialDelayPassed = false
    const check = ()=>{
      if (document.visibilityState === 'hidden') return
      const visible = [...document.querySelectorAll('[data-control=button] [data-glass-host]')].filter(el=>{
        const box = el.getBoundingClientRect()
        return box.width > 0 && box.bottom > 0 && box.top < window.innerHeight
      })
      if (!visible.length) return
      const drawn = visible.every(el=>el.hasAttribute('data-glass-ready'))
      if ((drawn || initialDelayPassed) && verified !== drawn) {
        verified = drawn
        post('optics','',drawn)
      }
    }
    const timer = setTimeout(()=>{initialDelayPassed=true;check()},2000)
    const observer = new MutationObserver(check)
    observer.observe(document.body,{subtree:true,attributes:true,attributeFilter:['data-glass-ready']})
    return ()=>{clearTimeout(timer);observer.disconnect()}
  },[page])
  return <main style={{height:page.height}}>{page.items.map(item=>
    <Control key={item.id+'/'+(item.confirmation ?? 0)} item={item} accent={page.accent}/>)}</main>
}
createRoot(document.getElementById('root')!).render(<Settings/>)
