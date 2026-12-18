// The renderer and solver share the same orthonormal frame and camera.
// Columns are the horizontal, vertical and normal directions of the glass.
function documentPose(t,gesture){
  const {cos,sin,exp,max}=Math;
  const age=t-.575,s=max(age,0);
  const hit=exp(-3.2*s);
  const y=age<0?1.02-2*t*t:hit*(.359*cos(6*s)-.192*sin(6*s))+.024*sin(2.1*s)+.008*sin(s*3.6);
  const x=.014*sin(1.2*s)+.025*hit;
  const z=(gesture?.roll||0)+.153+.037*sin(1.8*s)+.089*hit*cos(s*6.);
  const pitch=(gesture?.pitch||0)-.255+.06*sin(1.28*t)+hit*.17*sin(s*7.);
  const yaw=(gesture?.angle||0)-.276+.093*sin(.94*t)+.17*hit;
  const A=cos(z),B=sin(z),C=cos(pitch),D=sin(pitch),E=cos(yaw),F=sin(yaw);
  const axes=[A*E,-B*E,-F,A*F*D+B*C,A*C-B*F*D,E*D,A*F*C-B*D,-A*D-B*F*C,E*C];
  const origin=[x,y+(gesture?.lift||0),-.255*Math.exp(-18*(s-.36)**2)];
  function project(u,v){
   const scale=2.6/(2.6-origin[2]-axes[2]*u-axes[5]*v);
   return {x:(origin[0]+axes[0]*u+axes[3]*v)*scale,y:(origin[1]+axes[1]*u+axes[4]*v)*scale};
  }
  function local(x,y){
   // Intersect camera -> screen ray with the front plane.
   const k=(axes[6]*origin[0]+axes[7]*origin[1]+axes[8]*(origin[2]-2.6))/
           (axes[6]*x+axes[7]*y-axes[8]*2.6);
   const a=k*x-origin[0],b=k*y-origin[1],c=2.6*(1-k)-origin[2];
   return {u:a*axes[0]+b*axes[1]+c*axes[2],v:a*axes[3]+b*axes[4]+c*axes[5]};
  }
  function world(u,v,w=0){
   return {x:origin[0]+axes[0]*u+axes[3]*v+axes[6]*w,
    y:origin[1]+axes[1]*u+axes[4]*v+axes[7]*w,
    z:origin[2]+axes[2]*u+axes[5]*v+axes[8]*w};
  }
  return {origin,axes,project,local,world};
}

// Signed distance and outward normal of the same rounded outline as plate().
function glassEdge(u,v){
 const a=Math.abs(u)-.234,b=Math.abs(v)-.364;
 const x=Math.max(a,0),y=Math.max(b,0),len=Math.hypot(x,y);
 return {d:len+Math.min(0,Math.max(a,b))-.028,
  nx:Math.sign(u)*(len?x/len:Number(a>b)),ny:Math.sign(v)*(len?y/len:Number(b>=a))};
}

// Fixed-volume parcels leave the continuous held sheet. Positions and
// velocities are world-space xyz. Only the final drawing projects them.
function makeContact(state,height,disturb,recoil){
 const max=2600,unit=.00000265,spacing=.0125,kernel=.024;
 const {abs,min,sin,cos,sqrt,max:larger,floor}=Math;
 const clamp=(x,a,b)=>min(b,larger(a,x));
 const x=new Float32Array(max),y=new Float32Array(max),z=new Float32Array(max);
 const vx=new Float32Array(max),vy=new Float32Array(max),vz=new Float32Array(max);
 const density=new Float32Array(max),wet=new Uint8Array(max),age=new Float32Array(max);
 const returns=new Float32Array(48);
 const carry=new Float64Array(17),previous=new Float32Array(68);
 const metrics={};
 let n=0,serial=-1,clock=0,seed=0,oldPose=null;
 const rand=()=>((seed=seed*16807%2147483647)/2147483647);
 function reset(){
  n=0;serial=-1;clock=0;seed=4127;oldPose=null;
  carry.fill(0);
  Object.assign(metrics,{sent:0,hits:0,edge:0,returned:0,escaped:0,touching:0,peak:0,left:0,right:0});
 }
 reset();
 function launch(pose,px,py,dx,dy,speed,scale){
  // The lifted sheet is on the viewer's side of the document. Its back
  // surface jets into the pane. Off-edge parcels can pass behind it.
  const q=pose.local(px,py),plane=pose.world(q.u,q.v);
  const depth=plane.z+.025+.048*rand();
  const perspective=1-depth/2.6;
  const i=n++;
  x[i]=px*perspective;y[i]=py*perspective;z[i]=depth;
  vx[i]=clamp(dx*.49,-1.55,1.55)+(.5-rand())*(.28+.31*speed);
  vy[i]=clamp(dy*.32,-.93,.64)+(.5-rand())*(.32+.41*speed);
  vz[i]=-(.58+.51*scale+.28*speed)*(.86+.28*rand());
  density[i]=.28;wet[i]=0;age[i]=0;metrics.sent++;
 }
 function shed(pose,dt){
  const wave=state.crest,s=wave.spine;
  if(serial!==wave.serial){previous.set(s);carry.fill(0);serial=wave.serial}
  if(wave.phase==='idle')return;
  let total=0,remaining=0;
  const falling=wave.phase==='falling'||wave.phase==='merging';
  for(let k=1;k<=16;k++){
   const j=4*k,px=s[j],py=s[j+1],r=s[j+2];
   const len=s[j+3]-s[j-1];
   const dx=(px-previous[j])/dt,dy=(py-previous[j+1])/dt;
   const speed=min(2.8,Math.hypot(dx,dy));
   const above=clamp((py-height(px)-.005)/(.068+r*.36),0,1);
   // Upper sections carry a broader depth of water on a long sweep.
   const volume=len*2*r*(.012+.3*r+.061*wave.size*(k/16)**2)*above*wave.strength;
   total+=volume;
   const q=pose.local(px,py);
   const clearance=glassEdge(q.u,q.v).d;
   const overlap=clamp((.9*r+.022-clearance)/(.82*r+.035),0,1);
   let f=wave.fraction[k];
   if(!falling)f=min(1,f+dt*(.42+.55*speed));
   if(volume>0&&overlap>0&&len>.0001){
    // A hold draws a slow feed from the pool. A sweep shears off a
    // layer. Release empties the remaining sections over their footprint.
    const rate=falling?16:wave.phase==='rising'?1.85:1.24+4.4*speed;
    const amount=f*(1-Math.exp(-rate*dt*overlap));
    const ax=(px-s[j-4])/len,ay=(py-s[j-3])/len;
    carry[k]+=amount*volume;
    f-=amount;
    while(carry[k]>=unit&&n<max){
     const t=rand(),off=r*(rand()+rand()-1);
     launch(pose,px-ax*t*len-ay*off,py-ay*t*len+ax*off,dx,dy,speed,wave.size);
     carry[k]-=unit;
    }
    // Backpressure at the particle budget keeps surplus in the sheet.
    if(carry[k]>=unit){f=min(1,f+carry[k]/volume);carry[k]=0}
   }
   wave.fraction[k]=f;
   remaining+=volume*f;
  }
  previous.set(s);
  if(total>unit)wave.retained=remaining/total;
  for(let k=1;k<=16;k++){
   const f=wave.fraction;
   const avg=.25*(f[k-1]+2*f[k]+f[min(16,k+1)]);
   s[4*k+2]*=sqrt(avg);
  }
 }

 // A linked-cell neighbour search keeps the pressure solve local. Within
 // one kernel, short range repulsion limits compression and weak cohesion
 // keeps moving sheets together until their edges separate into strands.
 const head=new Int32Array(131072),next=new Int32Array(max);
 const hash=(i,j,k)=>(i+101*j+101*97*k)&131071;
 const offsets=[];
 for(let i=-1;i<=1;i++)for(let j=-1;j<=1;j++)for(let k=-1;k<=1;k++)offsets.push(hash(i,j,k));
 const bins=new Int32Array(max),rho=new Float32Array(max);
 const pairs=new Int32Array(max*28),dist=new Float32Array(pairs.length);
 function pressure(dt){
  let m=0;
  rho.fill(0,0,n);
  for(let i=0;i<n;i++){
   const cell=hash(floor(x[i]/kernel),floor(y[i]/kernel),floor(z[i]/kernel));
   bins[i]=cell;
   for(let o=0;o<27;o++){
    let j=head[(cell+offsets[o])&131071]-1;
    for(;j>=0;j=next[j]){
     const dx=x[i]-x[j],dy=y[i]-y[j],dz=z[i]-z[j];
     const d2=dx*dx+dy*dy+dz*dz;
     if(d2>=kernel*kernel||m===pairs.length)continue;
     const d=sqrt(d2)+.000001,q=1-d/kernel;
     rho[i]+=q*q;rho[j]+=q*q;
     pairs[m]=i*max+j;dist[m++]=d;
    }
   }
   next[i]=head[cell]-1;head[cell]=i+1;
  }
  for(let i=0;i<n;i++)head[bins[i]]=0;
  for(let p=0;p<m;p++){
   const i=floor(pairs[p]/max),j=pairs[p]-i*max,d=dist[p],q=1-d/kernel;
   const pressure=clamp((rho[i]+rho[j])*.5-1.28,-.12,3.5);
   const a=(.052*pressure*q+.21*larger(0,1-d/spacing)-.003*q)*dt*90/d;
   const damp=.095*q*dt*90;
   const u=(x[i]-x[j])*a+(vx[j]-vx[i])*damp;
   const v=(y[i]-y[j])*a+(vy[j]-vy[i])*damp;
   const w=(z[i]-z[j])*a+(vz[j]-vz[i])*damp;
   vx[i]+=u;vy[i]+=v;vz[i]+=w;vx[j]-=u;vy[j]-=v;vz[j]-=w;
  }
 }
 // Swept contact against the moving front, back and rounded sidewall.
 // Remove inward momentum relative to the pane, not relative to the camera.
 function integrate(pose,prev,dt){
  const a=pose.axes,b=prev.axes,p=pose.origin,old=prev.origin;
  let count=0,impulse=0,torque=0,flux=0,moment=0;
  returns.fill(0);
  for(let i=n-1;i>=0;i--){
   const X=x[i]-old[0],Y=y[i]-old[1],Z=z[i]-old[2];
   const prevW=X*b[6]+Y*b[7]+Z*b[8];
   density[i]+=(rho[i]-density[i])*.34;
   age[i]+=dt;
   vy[i]-=dt*3.75;
   const limit=min(1,2.65/sqrt(vx[i]**2+vy[i]**2+vz[i]**2));
   vx[i]*=limit;vy[i]*=limit;vz[i]*=limit;
   x[i]+=vx[i]*dt;y[i]+=vy[i]*dt;z[i]+=vz[i]*dt;
   const dx=x[i]-p[0],dy=y[i]-p[1],dz=z[i]-p[2];
   let u=dx*a[0]+dy*a[1]+dz*a[2],v=dx*a[3]+dy*a[4]+dz*a[5],w=dx*a[6]+dy*a[7]+dz*a[8];
   const radius=.0058;
   const front=prevW>=radius&&w<radius;
   const back=prevW<=-.029-radius&&w>-.029-radius;
   if(abs(u)<.276&&abs(v)<.406&&(front||back||(w>-.036&&w<.012))){
    const edge=glassEdge(u,v);
    const f=w-radius,g=-.029-w-radius,d=edge.d-radius;
    if(d<=0&&(front||back||larger(f,g)<0)){
     const side=!front&&!back&&d>larger(f,g);
     const sign=front?1:back?-1:f>g?1:-1;
     const nx=side?a[0]*edge.nx+a[3]*edge.ny:sign*a[6];
     const ny=side?a[1]*edge.nx+a[4]*edge.ny:sign*a[7];
     const nz=side?a[2]*edge.nx+a[5]*edge.ny:sign*a[8];
     const push=side?-d:sign===1?-f:-g;
     x[i]+=nx*push;y[i]+=ny*push;z[i]+=nz*push;
     const sx=(p[0]-old[0]+u*(a[0]-b[0])+v*(a[3]-b[3]))/dt;
     const sy=(p[1]-old[1]+u*(a[1]-b[1])+v*(a[4]-b[4]))/dt;
     const sz=(p[2]-old[2]+u*(a[2]-b[2])+v*(a[5]-b[5]))/dt;
     const impact=larger(0,(sx-vx[i])*nx+(sy-vy[i])*ny+(sz-vz[i])*nz);
     const first=!wet[i];
     // A small part of a fast sheet rebounds as a thin spray fan.
     const splash=first&&impact>.94&&rand()<.039;
     const bounce=first?(splash?.66:.065):.006;
     const damp=first?.94:Math.exp(-dt*(rho[i]>.58?3.1:11.3));
     vx[i]=sx+(vx[i]-sx+nx*impact*(1+bounce))*damp;
     vy[i]=sy+(vy[i]-sy+ny*impact*(1+bounce))*damp;
     vz[i]=sz+(vz[i]-sz+nz*impact*(1+bounce))*damp;
     if(first){
      metrics.hits++;
      if(splash){vx[i]+=(rand()-.5)*1.24;vy[i]+=.27+rand()*.76}
      if(side||edge.d>-.024)metrics.edge++;
      impulse+=impact;torque+=impact*x[i];wet[i]=1;
     }
     count++;
    }else if(wet[i]&&edge.d<0&&w>=radius&&w<.012){
     // Surface tension retains a thin film against the face.
     const pull=dt*6;
     vx[i]-=a[6]*pull;vy[i]-=a[7]*pull;vz[i]-=a[8]*pull;
    }
   }
   const landed=y[i]<=height(x[i]);
   if(landed||age[i]>3.4||abs(x[i])>.83){
    if(landed&&abs(x[i])<.72&&vy[i]<0){
     flux-=vy[i];moment-=x[i]*vy[i];
     returns[clamp(floor((x[i]+.75)*32),0,47)]+=larger(.1,-vy[i]);
    }
    if(landed)metrics.returned++;else metrics.escaped++;
    if(x[i]<-.25)metrics.left++;
    if(x[i]>.25)metrics.right++;
    --n;
    x[i]=x[n];y[i]=y[n];z[i]=z[n];vx[i]=vx[n];vy[i]=vy[n];vz[i]=vz[n];age[i]=age[n];wet[i]=wet[n];density[i]=density[n];
   }
  }
  if(flux>0){
   const landing=moment/flux;
   const impact=min(.27,flux*.0043);
   disturb(landing,-impact,.121);
   if(abs(landing)<.3)recoil(landing,impact*.255);
   if(flux>3&&state.beads.length<150){
    const px=landing+(rand()-.5)*.095;
    state.beads.push({bubble:true,x:px,y:height(px)-.018,vx:(rand()-.5)*.33,vy:-.16-.86*impact,
     age:0,size:.003+.007*rand()**3,life:.58});
   }
  }
  if(impulse>0)recoil(torque/impulse,impulse*.00081);
  for(let i=0;i<48;i++)if(returns[i]>0){
   const px=(i+.5)/32-.75;
   disturb(px,-min(.27,.0031*returns[i]),.048+.016*min(1,returns[i]/30));
   if(returns[i]>4&&state.beads.length<150){
    state.beads.push({x:px,y:height(px),vx:(rand()-.5)*.55,vy:.14+rand()*.43,age:0,size:.003+.006*rand(),life:.41});
   }
  }
  metrics.touching=min(count,n);metrics.peak=larger(metrics.peak,metrics.touching);
 }
 function step(t,dt){
  if(!n&&state.crest.phase==='idle'){oldPose=null;metrics.touching=0;clock=0;return}
  const pose=documentPose(t,state);
  shed(pose,dt);
  clock+=dt;
  if(clock<1/90-.000001)return;
  if(n){pressure(clock);integrate(pose,oldPose||pose,clock)}
  oldPose=pose;clock=0;
 }
 return {step,reset,metrics,x,y,z,vx,vy,vz,wet,age,density,get count(){return n}};
}

// Reconstruct a continuous thickness field for the refractive surface. Split
// behind/front before compositing so an overflow can pass behind the glass.
function waterFilm(gl){
 const h=480,w=h*1.5,field=new Uint8Array(w*h*2);
 const texture=gl.createTexture();
 gl.bindTexture(gl.TEXTURE_2D,texture);
 gl.texStorage2D(gl.TEXTURE_2D,1,gl.RG8,w,h);
 for(const key of [gl.TEXTURE_MAG_FILTER,gl.TEXTURE_MIN_FILTER])gl.texParameteri(gl.TEXTURE_2D,key,gl.LINEAR);
 for(const key of [gl.TEXTURE_WRAP_S,gl.TEXTURE_WRAP_T])gl.texParameteri(gl.TEXTURE_2D,key,gl.CLAMP_TO_EDGE);
 return (fluid,pose)=>{
  if(!fluid.count)return false;
  const a=pose.axes,p=pose.origin;
  field.fill(0);
  for(let j=0;j<fluid.count;j++){
   const X=fluid.x[j],Y=fluid.y[j],Z=fluid.z[j],k=2.6/(2.6-Z);
   const layer=(X-p[0])*a[6]+(Y-p[1])*a[7]+(Z-p[2])*a[8]<-.014?0:1;
   const x=(X*k+.75)*h-.5,y=(Y*k+.5)*h-.5;
   // Thin free edges resolve into smaller beads. The dense region is
   // smoothed over multiple neighbours to give a connected moving film.
   const thick=Math.min(1,fluid.density[j]*1.39);
   const size=(.0052+.013*thick)*k*h,inv=1/(size*size);
   const start=Math.max(0,Math.floor(x-size)),end=Math.min(w-1,Math.ceil(x+size));
   for(let v=Math.max(0,Math.floor(y-size));v<=Math.min(h-1,y+size);v++){
    const row=1-(y-v)**2*inv;
    for(let i=start;i<=end;i++){
     const gain=row-(x-i)**2*inv;
     if(gain<=0)continue;
     const n=2*(i+w*v)+layer;
     field[n]+=(255-field[n])*(.37-.084*thick)*gain*gain;
    }
   }
  }
  gl.bindTexture(gl.TEXTURE_2D,texture);
  gl.texSubImage2D(gl.TEXTURE_2D,0,0,0,w,h,gl.RG,gl.UNSIGNED_BYTE,field);
  return true;
 };
}
