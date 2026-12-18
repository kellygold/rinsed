const shots=new Map([
 ['small',{root:.01,x:.01,y:.056}],
 ['face',{root:-.12,x:.045,y:.32}],
 ['edge',{root:-.45,x:-.19,y:.33}],
 ['sweep',{root:-.47,x:.43,y:.38}],
 ['reverse',{root:.47,x:-.43,y:.38}]
]);
// One metre in this model is the visible height of the tank. A fixed substep
// keeps the damped wave equation stable even on a slow or uneven display.
function makeWater(canvas, enabled, demo=null) {
 // Optional single demonstration after the drop. It uses the same grab,
 // release, projection and impact code. Real input always takes priority.
 let preview=demo,started=false;
 function showGesture(t){
  if(!preview||t<3)return;
  if(!started){
   started=true;
   hand.startX=preview.root;hand.drag=-1;hand.caught=true;
   crest.grab(preview.root);
  }
  const travel=Math.min(1,Math.max(0,(t-3.4)/.4));
  hand.x=preview.root+(preview.x-preview.root)*travel;
  hand.y=preview.y;
  if(t>=3.93){release({type:'pointerup',pointerId:-1,pointerType:'touch'});preview=null}
 }
 function interrupt(){
  if(preview&&hand.drag===-1)release({type:'pointerup',pointerId:-1,pointerType:'touch'});
  preview=null;
 }
 const count=160,dx=1.5/(count-1),dt=1/180,clamp=(x,a,b)=>Math.max(a,Math.min(b,x));
 const level=new Float32Array(count),velocity=new Float32Array(count),dv=new Float32Array(count);
 const hand={x:0,y:0,near:false,drag:null,vx:0,vy:0,stamp:0,submerged:false,caught:false,impact:-1,startX:0};
 const state={level,rinsed:[0,0,0],beads:[],angle:0,pitch:0,roll:0,lift:0,x:0,y:0,shine:0};
 let previous=0,carry=0,cooldown=0,kick=0,spin=0;
 function smooth(lo,hi,v){
  const u=clamp((v-lo)/(hi-lo),0,1);
  return u*u*(3-2*u);
 }
 // Use a short path rather than a single report. This rejects pointer jitter,
 // including events batched together with almost identical timestamps.
 const path=[];
 let deepest=0;
 function stroke(x,y,stamp){
  if(!hand.near){path.length=0;deepest=0}
  const since=stamp-58;
  while(path.length>1&&path[1].stamp<=since)path.shift();
  path.push({x,y,stamp});
  const first=path[0];
  const seconds=Math.max(.026,(stamp-first.stamp)/1000);
  return {vx:clamp((x-first.x)/seconds,-4,4),vy:clamp((y-first.y)/seconds,-4,4)};
 }
 function base(x,t){
  // Match the shader's foreground wave during the settling drop.
  const age=Math.max(0,t-.575),r=Math.abs(x-.023);
  const d=r-.202-(x<0?.48:.38)*age+.018*Math.sin(x*27+age*4)+.023*Math.sin(13*x-age*5);
  const u=Math.min(1,age/.24);
  const surge=u*u*(3-2*u)*Math.exp(-2.25*Math.max(age-.35,0))*
   ((.115+.024*Math.sign(x))/(1+(d/.118)**2)+.019*Math.sin(29*d)/(1+(d/.27)**2)-.049/(1+(r/.23)**2)+.007);
  return -.055+.039*Math.sin(6.4*x-.88*t)+.012*Math.sin(x*11+1.1*t)
   +.0025*Math.sin(x*23-1.94*t)+.0014*Math.sin(41*x+t*2.1)+surge;
 }
 function height(x){
  const u=clamp((x+.75)/dx,0,count-1.01),i=Math.floor(u);
  return base(x,previous)+level[i]+(u-i)*(level[i+1]-level[i]);
 }
 function spray(x,y,energy,direction=0){
  const n=Math.round(4+energy*24);
  for(let j=0;j<n&&state.beads.length<155;j++){
   const r=Math.random;
   state.beads.push({x:x+.052*(r()-.5),y:y+.02*r(),vx:direction*.16+(r()-.5)*(.42+energy),
    vy:.11+r()*(.32+energy*.62),age:0,size:.003+.012*r()**3,life:.36+.36*r()});
  }
 }
 function disturb(x,amount,width){
  for(let i=1;i<count-1;i++){
   const u=(dx*i-.75-x)/width;
   velocity[i]+=amount*(1-2*u*u)*Math.exp(-u*u);
  }
 }
 // A fast entry launches water out to the sides. The centre impulse has
 // negative sign, and the two flanks of disturb() return the displaced water.
 function plunge(x,vx,energy){
  // Pressure builds gradually. Only the energetic part of a hit makes spray.
  const foam=energy*smooth(.07,.33,energy);
  const radius=.068+.072*energy;
  disturb(x,-2.65*energy,radius);
  const random=Math.random;
  for(let j=0;j<Math.round(34*foam)&&state.beads.length<155;j++){
   const side=j%2?1:-1;
   const bx=x+side*radius*(.47+random()*.62);
   state.beads.push({toGlass:energy>.4&&j%3===0,x:bx,y:height(bx)+.009,vx:side*(.09+random()*.48)*energy+vx*.15,
    vy:.16+energy*(.48+.93*random()),age:0,size:.003+.014*random()**3,life:.52+random()*.33});
  }
  // Entrained air follows the stroke briefly, then floats back to the surface.
  for(let i=0;i<Math.floor(14*foam)&&state.beads.length<155;i++){
   state.beads.push({bubble:true,x:x+(random()-.5)*radius,y:height(x)-.025,
    vx:vx*.23+(random()-.5)*.44,vy:-(.48+random()*1.22)*energy,
    age:0,size:.004+random()**3*.013,life:.65+.6*random()});
  }
  cooldown=.1;
 }
 const crest=makeCrest(height,base,(x,drift,energy)=>{
  // Split the impact between the lip and the returning water at the root.
  disturb(crest.root,-.76*energy,.15);
  plunge(x,drift*2,.82*energy);
  const contact=Math.exp(-((Math.max(0,Math.abs(x)-.19)/.17)**2));
  kick-=.71*energy*contact;
  spin+=energy*contact*clamp(4.4*x+drift,-1,1)*1.25;
  if(energy>.23)spray(x,height(x),energy*.65,drift*2);
 });
 state.crest=crest;
 state.contact=makeContact(state,height,disturb,(x,strength)=>{
  kick-=.57*strength;
  spin+=clamp(4.5*x,-1,1)*strength*1.07;
 });
 function active(){return enabled()&&previous>1.08}
 function sample(e,box){
  const x=clamp((e.clientX-box.left)/box.height-.75,-.68,.68);
  const y=clamp(.5-(e.clientY-box.top)/box.height,-.44,.44);
  const elapsed=clamp((e.timeStamp-hand.stamp)/1000,.003,.09);
  const dx=x-hand.x,dy=y-hand.y;
  const vx=clamp(dx/elapsed,-4,4),vy=clamp(dy/elapsed,-4,4);
  const surface=height(x);
  const motion=stroke(x,y,e.timeStamp);
  deepest=Math.max(deepest,Math.min(surface,base(x,previous))-y);
  if(!hand.near){
   hand.submerged=y<surface-.025;
   hand.vx=hand.vy=0;
  }else{
   // Sweep the segment, including when a coalesced move skips the entire
   // surface. Compare both endpoints at the same simulation time.
   const blend=1-Math.exp(-elapsed*53);
   hand.vx+=(vx-hand.vx)*blend;
   hand.vy+=(vy-hand.vy)*blend;
   // One unpressed flick per trip through the surface. Only a stroke
   // from underwater can launch a curl, and only as it leaves the water.
   if(dy>0&&deepest>0&&y>surface+.012){
    const power=smooth(.78,3.4,motion.vy)*smooth(.06,.165,deepest);
    if(hand.drag===null&&crest.phase==='idle'&&power>.012){
     const start=hand.y-height(hand.x);
     const fraction=clamp(-start/Math.max(.00001,y-surface-start),0,1);
     const exit=hand.x+dx*fraction;
     crest.flick(exit,motion.vx,power);
     cooldown=.14;
    }
    deepest=0;
   }
   if(y>base(x,previous)+.022&&(hand.drag!==null||y>surface+.045))hand.submerged=false;
   if(hand.drag!==null&&!hand.caught&&y<=surface+.018){
    hand.caught=true;
    hand.startX=x;
   }
   if(dy<0&&!hand.submerged&&previous-hand.impact>.095){
    // When returning a held crest, hit the resting surface. Otherwise use
    // the moving surface so the entry point follows travelling waves.
    const boundary=u=>hand.drag!==null&&hand.caught?base(u,previous):height(u);
    const start=hand.y-boundary(hand.x),end=y-boundary(x);
    if(end<=0&&start>-.05){
     const fraction=clamp(start/Math.max(.00001,start-end),0,1);
     const hitX=hand.x+dx*fraction;
     const slope=(boundary(hitX+.012)-boundary(hitX-.012))/.024;
     const normalSpeed=(motion.vx*slope-motion.vy)/Math.hypot(1,slope);
     const speed=clamp(normalSpeed,0,Math.max(0,-motion.vy)*1.2);
     const energy=.095*smooth(.08,.84,speed)+.905*smooth(.55,3.65,speed);
     hand.submerged=true;hand.impact=previous;hand.caught=true;
     if(crest.phase==='held'&&crest.top>height(hitX)+.09){
      // A fast downward reversal throws the suspended water back in.
      crest.release(motion.vx,motion.vy);
     }else{
      if(crest.phase==='held')crest.reset();
      plunge(hitX,motion.vx,energy);
     }
    }
   }
  }
  Object.assign(hand,{x,y,stamp:e.timeStamp,near:true});
 }
 function pointer(e){
  if(e.isPrimary&&preview)interrupt();
  if(!active()||!e.isPrimary||hand.drag!==null&&hand.drag!==e.pointerId)return;
  const box=canvas.getBoundingClientRect();
  const points=e.getCoalescedEvents?.();
  if(points?.length)for(const event of points)sample(event,box);
  else sample(e,box);
 }
 function down(e){
  if(e.isPrimary&&preview)interrupt();
  if(!active()||!e.isPrimary||e.button!==0||hand.drag!==null)return;
  pointer(e);canvas.setPointerCapture(e.pointerId);
  hand.drag=e.pointerId;hand.startX=hand.x;canvas.classList.add('holding');
  const gap=hand.y-height(hand.x);
  hand.caught=gap<.06;
  if(Math.abs(gap)<.064&&previous-hand.impact>.1){
   disturb(hand.x,-.105,.092);
  }
 }
 function release(e){
  if(hand.drag!==e.pointerId)return;
  hand.drag=null;canvas.classList.remove('holding');
  if(crest.phase==='held'){
   if(e.type==='pointerup'&&active()){
    crest.release(hand.vx,hand.vy);
    if(crest.size>.39)spray(crest.tip,crest.spine[65],.22*crest.size,hand.vx);
   }else crest.reset();
  }
  hand.caught=false;
  if(e.pointerType!=='mouse'||e.type!=='pointerup')hand.near=false;
 }
 canvas.addEventListener('pointerdown',down);
 canvas.addEventListener('pointermove',pointer);
 for(const event of ['pointercancel','pointerup','lostpointercapture'])canvas.addEventListener(event,release);
 canvas.addEventListener('pointerleave',()=>{if(hand.drag===null)hand.near=false});
 function reset(){
  preview=demo;started=false;
  state.rinsed.fill(0);level.fill(0);velocity.fill(0);state.beads.length=0;carry=0;previous=0;cooldown=0;kick=spin=0;crest.reset();state.contact.reset();
  Object.assign(state,{angle:0,pitch:0,roll:0,shine:0,lift:0});
  if(hand.drag!==null&&hand.drag!==-1&&canvas.hasPointerCapture(hand.drag))canvas.releasePointerCapture(hand.drag);
  Object.assign(hand,{drag:null,near:false,vx:0,vy:0,stamp:0,submerged:false,caught:false,impact:-1,startX:0});
  canvas.classList.remove('holding');
 }
 function splash(){
  if(!active())return;
  interrupt();
  plunge(.02,0,.82);
 }
 function step(t){
  if(preview)showGesture(t);
  const drag=hand.drag!==null,near=hand.near;
  const x=hand.x,y=hand.y;
  hand.vx*=.947;hand.vy*=.947;cooldown-=dt;

  const speed=Math.hypot(hand.vx,hand.vy);
  const move=near&&Math.abs(x)<.35&&Math.abs(y)<.41;
  state.angle+=((move?-.28*x:0)-state.angle)*.048;
  state.pitch+=((move?.19*y:0)-state.pitch)*.046;
  state.x+=(x-state.x)*.11;state.y+=(y-state.y)*.11;
  state.shine+=((move?1:0)-state.shine)*.06;
  // Distinguish pulling a crest from pushing through the surface. The
  // surface can close over a submerged pointer even with the button held.
  const gap=y-height(x);
  const depth=Math.max(0,base(x,t)-y);
  const pulling=drag&&hand.caught&&depth<.016&&!hand.submerged;
  if(pulling&&crest.phase!=='held'&&y>base(x,t)+.012)crest.grab(hand.startX);
  crest.step(t,dt,x,y);
  state.contact.step(t,dt);
  if(crest.phase==='held'&&crest.size>.31&&cooldown<=0){
   // A few beads escape the lip even when held still.
   const reach=crest.tip-crest.root;
   for(let k=0;k<2&&state.beads.length<155;k++){
    const j=4*(12+Math.floor(5*Math.random()));
    state.beads.push({
     x:crest.spine[j]+.036*(Math.random()-.5),y:crest.spine[j+1]+crest.spine[j+2],age:0,
     vx:reach*.6+.23*(Math.random()-.5),vy:.13+Math.random()*.38,
     size:.0025+.007*Math.random()**3,life:.35+.17*Math.random()
    });
   }
   cooldown=.039/crest.size;
  }
  const coupling=near?Math.exp(-((Math.max(gap,0)/.095)**2)-depth*5):0;
  const along=clamp(hand.vx,-2.6,2.6);
  const vertical=clamp(hand.vy,-2.6,2.6);
  const recover=clamp((t-hand.impact)/.16,0,1);
  const force=vertical>0?vertical*(drag?8:4.2)*Math.exp(-depth*8):vertical*3.6*(hand.submerged?recover*.6:.35);
  const moving=speed>.72&&near&&Math.abs(gap)<.074&&crest.phase==='idle';
  if(moving&&cooldown<=0&&recover===1&&(vertical>.18||Math.abs(along)>.44)){
   spray(x,height(x),Math.min(.32,speed*.115),along);
   cooldown=.096;
  }
  for(let i=1;i<count-1;i++){
   const delta=dx*i-.75-x;
   const curvature=level[i-1]-2*level[i]+level[i+1];
   const diffusion=velocity[i-1]-2*velocity[i]+velocity[i+1];
   const friction=3.7+Math.max(0,13-Math.min(i,count-1-i));
   let a=3400*curvature+24*diffusion-16*level[i]-friction*velocity[i];
   if((crest.phase==='held'||crest.phase==='rising')&&crest.strength>0){
    // Draw water toward the foot from both sides.
    const u=(dx*i-.75-crest.root)/.21;
    a-=crest.strength*.75*u*u*Math.exp(-u*u);
   }else if(near){
    const u=delta/(.079+.23*depth);
    // The forward side rises and the trailing side dips on lateral passes.
    a+=coupling*Math.exp(-u*u)*(force+u*along*14+Math.abs(along)*2.7);
   }
   dv[i]=a;
  }
  for(let i=1;i<count-1;i++){
   velocity[i]=clamp(velocity[i]+dt*dv[i],-3.5,3.5);
   level[i]=clamp(level[i]+dt*velocity[i],-.24,.41);
  }
  kick*=.925;spin*=.934;
  const weight=crest.strength*Math.max(0,crest.top)*Math.exp(-((crest.root/.29)**2));
  state.lift+=((level[75]+level[85])*.082+.086*weight-state.lift)*.024+kick*dt;
  state.roll+=((level[59]-level[100])*.25-.69*weight*crest.root-state.roll)*.029+spin*dt;
  // Hold each bar briefly as the interactive crest washes over its row.
  let peak=-1;
  for(let i=57;i<=102;i++){
   if(level[i]>.028)peak=Math.max(peak,base(dx*i-.75,t)+level[i]);
  }
  if(crest.strength>.2)for(let i=0;i<crest.spine.length;i+=4){
   const x=crest.spine[i],y=crest.spine[i+1],r=crest.spine[i+2];
   if(Math.abs(x)<.19+r)peak=Math.max(peak,y+r);
  }
  for(let row=0;row<3;row++){
   const wet=peak>-.20+.20*row+state.lift;
   state.rinsed[row]=clamp(state.rinsed[row]+dt*(wet?5:-.78),0,1.75);
  }
  for(let j=state.beads.length-1;j>=0;j--){
   const b=state.beads[j];
   if(b.bubble){
    b.vy+=(.23-b.vy)*dt*5.5;
    b.vx*=1-3*dt;
   }else b.vy-=dt*3.85;
   b.x+=dt*b.vx;b.y+=dt*b.vy;b.age+=dt;
   const distance=b.y-height(b.x);
   if(b.age>b.life||(b.bubble?distance>0&&b.vy>0:distance<-.018&&b.vy<0))state.beads.splice(j,1);
  }
 }
 function advance(t){
  if(t<previous)reset();
  carry+=clamp(t-previous,0,.085);previous=t;
  while(carry>=dt){carry-=dt;step(t-carry)}
  canvas.classList.toggle('ready',active());
  canvas.classList.toggle('suggest',active()&&t<7&&!hand.near&&!demo);
  return state;
 }
 return {advance,reset,state,splash};
}
