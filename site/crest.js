// A held crest can overhang itself. Represent it as a tapered curved sheet,
// joined to the shallow wave solver at its root and again at impact.
// Each station encodes x, y, half-width and distance along the sheet.
function makeCrest(height,base,crash) {
 const spine=new Float32Array(17*4);
 const clamp=(x,lo,hi)=>Math.max(lo,Math.min(hi,x));
 const wave={spine,phase:'idle',strength:0,root:0,top:0,tip:0,reach:0};
 let rise=0,bend=0,vertical=0,horizontal=0,drop=0,fall=0,energy=0,drift=0;
 let age=0,peak=0,duration=0,spanTarget=0;
 // fraction[i] is the undischarged part of a cross section.
 const fraction=wave.fraction=new Float32Array(17);
 function reset(){
  fraction.fill(1);wave.flight=0;wave.retained=1;wave.serial=(wave.serial||0)+1;
  wave.phase='idle';wave.strength=0;
  wave.size=wave.top=wave.tip=wave.reach=0;spine.fill(0);
  rise=bend=vertical=horizontal=drop=fall=0;
 }
 function grab(x){
  reset();
  wave.root=x;
  wave.phase='held';
 }
 // A free crest spends its momentum as it climbs. The lip travels
 // sideways later than the body so it opens into a curl near the apex.
 function flick(x,vx,power){
  reset();
  wave.root=x;
  wave.phase='rising';
  const side=Math.abs(vx)>.25?Math.sign(vx):(x>0?-1:1);
  peak=.078+.245*power;
  duration=.135+.14*Math.sqrt(power);
  spanTarget=side*(.08+.156*power+.047*Math.min(1,Math.abs(vx)));
  age=0;
  drift=spanTarget*.88;
  energy=.065+.54*power;
 }
 function release(vx,vy){
  if(wave.phase!=='held')return;
  if(rise<.028){reset();return}
  wave.phase='falling';
  energy=clamp(1.8*rise+.55*Math.abs(bend)+.09*Math.abs(vy),.12,1)*Math.min(1,rise/.18);
  drift=clamp(.65*bend+.27*vx+.19*horizontal,-.66,.66);
  fall=clamp(-.32*vy-.16*vertical,-.36,1.5);
 }
 function step(t,dt,x,y){
  if(wave.phase==='idle')return;
  const root=wave.root,waterline=base(root,t);
  if(wave.phase==='rising'){
   age+=dt;
   const u=Math.min(1,age/duration);
   rise=peak*u*(2-u);
   bend=spanTarget*u*u*(2.7-1.7*u);
   if(u===1)wave.phase='falling';
  }else if(wave.phase==='held'){
   const target=clamp(y-waterline,0,.49);
   // Two damped springs give the lip inertia when the hand changes direction.
   vertical+=dt*(460*(target-rise)-36*vertical);
   horizontal+=dt*(315*(x-root-bend)-30*horizontal);
   rise=clamp(rise+vertical*dt,0,.495);
   bend+=horizontal*dt;
  }else{
   wave.flight+=dt;
   fall+=dt*4.95;
   drop+=fall*dt;
   bend+=drift*dt;
   if(drop>rise+.17){reset();return}
  }
  wave.size=clamp(rise/.36,0,1);
  const scale=Math.min(1,rise/.18),span=bend*scale;
  const curl=Math.min(1,Math.abs(span)/(.1+.53*rise));
  const flex=.007*scale*Math.sin(4.2*t+root*9);
  const a=root,b=root-.018*span+flex,c=root+span*.32+flex,d=root+span;
  const h=rise-(.047-.021*curl)*scale;
  const first=waterline-.071*scale;
  const last=waterline+h-.049*curl*scale;
  const high=waterline+h*(.83+.405*curl);
  const depth=drop/Math.max(rise,.025);
  const slide=clamp((depth-.75)*2.6,0,1);
  wave.strength=clamp((rise-.008)/.055,0,1)*(1-clamp((drop-rise-.025)/.13,0,1));
  wave.top=-1;
  let length=0;
  for(let i=0;i<=16;i++){
   const j=i*4,u=i/16,v=1-u;
   const px=v*v*v*a+3*v*v*u*b+3*v*u*u*c+u*u*u*d+.004*scale*u*Math.sin(12*u-t*5);
   // The leading edge accelerates first, folding back into the pool.
   const py=v*v*v*first+3*v*v*u*(waterline+h*.52)+3*v*u*u*high+u*u*u*last
    -drop*(.48+.52*u*u+.45*slide*v)+.005*scale*u*Math.sin(15*u-t*6);
   const radius=scale*(.047-.023*curl+(.060+.14*rise)*v*v+.053*v+.003*Math.sin(13*u-5*t)*u);
   if(i)length+=Math.hypot(px-spine[j-4],py-spine[j-3]);
   spine[j]=px;spine[j+1]=py;spine[j+2]=radius;spine[j+3]=length;
   wave.top=Math.max(wave.top,py+radius);
  }
  wave.tip=spine[64];wave.reach=length;
  if(wave.phase==='falling'&&fall>0&&spine[65]-spine[66]<=height(wave.tip)){
   wave.phase='merging';
   crash(clamp(wave.tip,-.65,.65),drift,energy*wave.retained);
  }
 }
 reset();
 return Object.assign(wave,{reset,grab,step,release,flick});
}
