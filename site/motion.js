const $=q=>document.querySelector(q);
const tank=$('.tank'), canvas=$('canvas'),pause=$('#pause'),replay=$('#replay');
const reduce=matchMedia('(prefers-reduced-motion: reduce)');
const still=new URLSearchParams(location.search).get('t');
let running=still===null&&!reduce.matches,time=still===null?(running?0:2.12):Number(still);
let last=0,visible=true,render,loop;
const touch=matchMedia('(pointer: coarse)');
// Limit fill rate on high-density touchscreens. The solver still steps at 90 Hz.
function pixelWidth(){
 const max=touch.matches?1050:1650;
 return Math.max(300,Math.round(Math.min(max,tank.clientWidth*Math.min(1.65,devicePixelRatio+.25))/3)*3);
}
let width=pixelWidth();
const demo=shots.get(new URLSearchParams(location.search).get('demo'));
const water=makeWater(canvas,()=>running&&visible&&!document.hidden,demo);
function paint(t){

 if(canvas.width!==width){canvas.width=width;canvas.height=width*2/3}
 render(t,water.advance(t));
 const tab=running&&t>1.08?0:-1;if(canvas.tabIndex!==tab)canvas.tabIndex=tab; tank.classList.add('live');
}
function tick(now){
 if(!running||!visible||document.hidden)return;
 if(last)time+=Math.min(.085,(now-last)*.001);
 // Keep the idle scene at 30 fps on touchscreens. Restore full speed for
 // the drop, a gesture and the falling spray.
 if(touch.matches&&time>3&&last&&now-last<32&&!canvas.classList.contains('holding')&&
    water.state.crest.phase==='idle'&&!water.state.beads.length){
  loop=requestAnimationFrame(tick);return;
 }
 last=now;paint(time);loop=requestAnimationFrame(tick);
}
function refresh(){
 document.documentElement.classList.toggle("paused",!running);
 cancelAnimationFrame(loop);last=0;
 pause.textContent=running?'Ⅱ  Pause motion':'▷  Play motion';
 if(running&&visible&&!document.hidden)loop=requestAnimationFrame(tick);
 else if(!running)paint(time);
}
function fallback(){
 cancelAnimationFrame(loop);tank.classList.remove('live');
 pause.hidden=replay.hidden=true;
}
try{
 render=createRain(canvas);paint(time);
 canvas.setAttribute('role','button');
 canvas.setAttribute('aria-label','Flick up through the water for a wave. Hold the water, lift and move sideways to curl it. Release to splash, or press Space.');
 canvas.onkeydown=e=>{
  if(e.key===' '||e.key==='Enter'){e.preventDefault();if(!e.repeat)water.splash()}
 };
 pause.onclick=()=>{water.reset();running=!running;refresh()};
 replay.onclick=()=>{water.reset();running=true;time=0;refresh()};
 reduce.onchange=()=>{water.reset();running=!reduce.matches;time=2.12;refresh()};
 document.addEventListener('visibilitychange',refresh);
 new IntersectionObserver(([entry])=>{visible=entry.isIntersecting;refresh()}).observe(tank);
 new ResizeObserver(()=>{
  width=pixelWidth();
  if(!running&&width!==canvas.width)paint(time);
 }).observe(tank);
 canvas.addEventListener('webglcontextlost',fallback);
 refresh();
}catch(e){console.warn(e);fallback()}
