import {test,expect} from "bun:test"
import {advance} from "./Spring"
import type {BloodSpringPool} from "./vendor/landing-base/src/landing/bloodMotion"
import {SITE_MOTION, Ticker} from "./vendor/landing-base/src/landing/rollModel"

test("at 30, 60 and 120 Hz the same spring travels the same distance",()=>{
  const expected=advance(0,0,1,.3)
  expect(expected.x).toBeGreaterThan(.94)
  expect(expected.x).toBeLessThan(.96)
  for(const hz of [30,60,120]){
    let state={x:0,v:0}
    for(let frame=0;frame<hz*.3;frame++){
      state=advance(state.x,state.v,1,1/hz)
    }
    expect(state.x).toBeCloseTo(expected.x,10)
    expect(state.v).toBeCloseTo(expected.v,10)
  }
})

test("a reversal preserves velocity before coming to rest",()=>{
  const a=advance(0,0,1,.08)
  const b=advance(a.x,a.v,0,0)
  expect(b.x).toBe(a.x)
  expect(b.v).toBe(a.v)
  expect(advance(b.x,b.v,0,.005).x).toBeGreaterThan(b.x)
  expect(advance(b.x,b.v,0,1).x).toBeCloseTo(0,4)
})

test("Ticker.moving tracks both the reel on sign changes and digit wheels",()=>{
  const active=new Set<number>(), values=new Map<number,number>(), freed=new Set<number>()
  let next=0
  const bank={
    alloc(x:number){ const id=next++; values.set(id,x); return id },
    free(id:number){ if(id>=0){ active.delete(id); freed.add(id) } },
    set(id:number,to:number){ values.set(id,to); active.add(id) },
    moving(id:number){ return active.has(id) },
    x(id:number){ return values.get(id)??0 },
    target(id:number){ return values.get(id)??0 },
  } as unknown as BloodSpringPool
  const ticker=new Ticker(bank,"right",{n:5},0)
  expect(ticker.moving()).toBe(false)
  ticker.update({n:-5},1,0,SITE_MOTION)
  expect(active.has(ticker.reel)).toBe(true)
  expect(ticker.moving()).toBe(true)
  active.delete(ticker.reel)
  expect(ticker.moving()).toBe(false)
  ticker.update({n:-6},1,0,SITE_MOTION)
  expect(active.has(ticker.reel)).toBe(false)
  expect(ticker.moving()).toBe(true)
  active.clear()
  expect(ticker.moving()).toBe(false)
  ticker.dispose()
  expect(freed.has(ticker.reel)).toBe(true)
})