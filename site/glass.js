// Geometry, light, engraving and water are generated entirely on the GPU.
// World coordinates are in units of canvas height, with +Y up.
const sceneVS=`#version 300 es
out vec2 screen;
void main(){
 vec2 corner=vec2((gl_VertexID<<1)&2,gl_VertexID&2);
 screen=(corner-.5)*vec2(1.5,1.);
 gl_Position=vec4(corner*2.-1.,0.,1.);
}`;
const sceneFS=`#version 300 es
precision highp float;
in vec2 screen;
out vec4 outColor;
uniform float t,px;
uniform vec3 origin;
uniform mat3 axes;
uniform vec3 bars;
uniform vec4 heights[40];
uniform vec3 hand;
uniform vec4 spine[17];
uniform float held,collapse;
uniform bool splashed;
uniform highp sampler2D film;
float sampleHeight(int i){return heights[i/4][i%4];}
float wake(float x){
 float f=clamp((x+.75)*106.,1.,157.999);
 int i=int(f);
 float a=sampleHeight(i-1),b=sampleHeight(i),c=sampleHeight(i+1),d=sampleHeight(i+2);
 float k=fract(f);
 return b+.5*k*((c-a)+k*((2.*a-5.*b+4.*c-d)+k*(3.*(b-c)-a+d)));
}
const vec3 ice=vec3(.72,.87,1.);
const vec3 aqua=vec3(.08,.78,1.);
const vec3 moon=vec3(.95,.98,1.);
float sat(float a){return clamp(a,0.,1.);}
float glow(float a,float w){return w*w/(a*a+w*w);}
float hash(vec2 p){
 vec3 p3=fract(vec3(p.xyx)*vec3(.1031,.1030,.0973));
 p3+=dot(p3,p3.yzx+33.33);
 return fract((p3.x+p3.y)*p3.z);
}
float noise(vec2 p){
 vec2 i=floor(p), f=fract(p);f=f*f*(3.-2.*f);
 return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),
 mix(hash(i+vec2(0,1)),hash(i+1.),f.x),f.y);
}
float detail(vec2 p){
 return noise(p)*.55+noise(p*2.17)*.26+noise(p*4.27)*.13+noise(p*10.)*.06;
}
float rect(vec2 q,vec2 b,float r){
 vec2 d=abs(q)-b+r;
 return length(max(d,0.))+min(max(d.x,d.y),0.)-r;
}
float cover(float d){return 1.-smoothstep(-.68*px,.68*px,d);}
float glint(vec2 q){
 float d=length(q);
 return glow(d,.0035)+.23*glow(d,.019)+.23*glow(q.y,.00085)*glow(q.x,.033);
}
// Fold the light field along two intersecting, travelling ripple families.
float caustic(vec2 p){
 p=mat2(.91,.42,-.42,.91)*p*vec2(1.26,1.54);
 p+=.004*sin(61.*p.yx+t)+.008*sin(24.*p.xy-1.3*t)+.0012*sin(121.*p.yx-1.5*t);
 vec2 q=vec2(32.,26.)*p+vec2(t*.75,-t*.44);
 q+=.48*sin(q.yx+t*.63)+.22*cos(q.xy*1.9-t*.6);
 vec2 a=sin(q);
 float x=glow(a.x,.073),y=glow(a.y,.087);
 return (.48*x+.44*y+1.81*x*y+.16*glow(a.x,.42)+.12*glow(a.y,.4))*(.05+noise(q*.63+t*.13))*(.26+1.45*detail(p*8.+t*.34));
}
float surge(float x){
 float age=max(t-.575,0.);
 float r=abs(x-.023);
 float edge=r-.202-(x<0.?.48:.38)*age;
 float drift=.018*sin(x*27.+age*4.)+.023*sin(13.*x-age*5.);
 edge+=drift;
 return smoothstep(.0,.24,age)*exp(-2.25*max(age-.35,0.))*
   ((.115+.024*sign(x))*glow(edge,.118)+.019*sin(29.*edge)*glow(edge,.27)-.049*glow(r,.23)+.014*noise(vec2(58.*x,age*3.)));
}
float level(float x,float z){
 return wake(x+.022*z)*(1.-.32*z)-.055+.039*sin(6.4*x-.88*t+z)+.012*sin(11.*x+1.1*t+z*2.)
 +.0025*sin(x*23.-1.94*t+z)+.0014*sin(41.*x+t*2.1)+surge(x)
 +.006*(detail(vec2(x*19.-t*1.2,z+.41*t))-.5);
}
// A sharp, multi-layered strip of moving specular highlights at grazing incidence.
vec3 water(vec2 p,float dy,vec3 scene){
 if(abs(dy)>.165)return scene;
 float x=p.x;
 float choppy=surge(x)*.47+min(.031,abs(wake(x))*.13);
 float w=.028+choppy+.009*sin(10.*x+t*.93)+.009*noise(vec2(19.*x,t*.6));
 w=max(w,.013);
 float d=dy/w;
 vec2 uv=vec2(x*7.-t*.62,d*1.06);
 float roll=detail(uv+vec2(.2,t*.41));
 float ripples=detail(uv*vec2(4.,2.4)-vec2(0.,t*.8));
 float lens=d+.79*(roll-.5)+.29*(ripples-.5);
 float a=sin(7.*lens+5.*roll+1.8*ripples);
 float b=cos(21.*lens-6.*roll+4.*ripples);
 float spec=pow(max(0.,a*.72+b*.28),5.);
 float bright=pow(sat(1.8*ripples-.2),3.);
 float seams=glow(lens-.47,.025)+glow(lens+.37,.06)*.5+glow(lens,.045);
 float body=1.-smoothstep(.22,1.01,abs(lens));
 vec3 c=mix(ice*.034,aqua*.28,roll)*(.46+.61*a);
 c+=ice*(spec*1.6+bright*.29+pow(max(b,0.),9.)*.23)*(.44+.7*roll);
 c+=moon*seams*(.35+bright+.46*roll);
 c+=vec3(.85,.94,1.)*glow(lens-.59,.033)*(.36+bright*.9);
 c+=aqua*glow(lens+.32,.17)*.23;
 c+=moon*pow(sat(b*ripples*1.42),12.)*2.;
 float net=pow(sat(2.7*(ripples-.43)+.23*sin(34.*lens+roll*22.)),4.);
 c+=moon*net*.74;
 return mix(scene,c,body)+ice*glow(lens-.81,.063)*bright*.27;
}
float strip(vec2 uv,float x,float w,float y,float h){
 vec2 d=abs(uv-vec2(x+.5*w,y))-vec2(w*.5,h);
 return max(d.x,d.y);
}
vec3 engrave(vec2 q,vec3 glass,float wet,float light){
 // Synthetic linework only. Cuts are independent of the live product.
 vec2 st=vec2(q.x+.202,.328-q.y);
 float ink=2.;
 float wide=.40;
 for(int i=0;i<4;i++){
  float y=float(i)*.178-(i==2?.06:0.);
  float j=st.y-y;
  float a=strip(st,0.,wide,y,.0042);
  float b=strip(st,0.,i==1?.355:.37,y+.029,.0042);
  float c=strip(st,0.,i==0?.26:i==1?.31:.4,y+.058,.0042);
  if(i==2)b=min(strip(st,0.,.093,y+.029,.0042),strip(st,.298,.102,y+.029,.0042));
  if(i==3){a=2.;b=strip(st,0.,.256,y+.094,.0042);c=strip(st,0.,.379,y+.065,.0042);}
  ink=min(ink,min(a,min(b,c)));
 }
 ink=min(ink,strip(st,0.,.32,.113,.004));
 ink=min(ink,strip(st,.102,.187,.325,.004));
 ink=min(ink,strip(st,0.,.385,.546,.004));
 ink=min(ink,strip(st,0.,.39,.409,.004));
 ink=min(ink,strip(st,0.,.344,.438,.004));
 ink=min(ink,strip(st,0.,.372,.497,.004));
 float bar=min(bars.x<.003?1.:strip(st,0.,.325*bars.x,.113,.017),
 min(bars.y<.003?1.:strip(st,.098,.195*bars.y,.325,.018),
 bars.z<.003?1.:strip(st,0.,.389*bars.z,.546,.018))); 
 vec3 silver=mix(ice,moon,.68)*(.78+.16*sin(st.x*11.+st.y*9.+t*.52)+light*.15);
 silver*=mix(vec3(1.),vec3(.62,.9,1.),wet);
 vec3 c=mix(glass,silver+.22*glow(ink,.00085),cover(ink));
 return mix(c,vec3(.001,.004,.007),cover(bar));
}
// Treat the deposited water as a shallow convex lens. Read neighbouring
// thicknesses in screen space to bend the engraving and pick up strip lights.
vec3 lensAt(vec2 p,int channel){
 if(!splashed)return vec3(0.);
 vec2 q=p/vec2(1.5,1.)+.5;
 float f=texture(film,q)[channel];
 if(f<.01)return vec3(0.);
 vec2 d=1.6/vec2(textureSize(film,0));
 float x=texture(film,q-vec2(d.x,0))[channel]-texture(film,q+vec2(d.x,0))[channel];
 float y=texture(film,q-vec2(0,d.y))[channel]-texture(film,q+vec2(0,d.y))[channel];
 return vec3(x,y,f);
}
vec3 filmLight(vec3 scene,vec3 lens,float strength){
 if(lens.z<.03)return scene;
 vec3 n=normalize(vec3(lens.xy*3.78,1.));
 float rim=length(n.xy);
 float light=max(0.,dot(n,normalize(vec3(-.56,.76,.59))));
 float sparkle=pow(light,21.)+.69*pow(max(0.,dot(n,normalize(vec3(.74,-.45,.8)))),32.);
 float edge=glow(lens.z-.16,.054)*rim;
 float swirls=detail(screen*vec2(39.,23.)+vec2(n.x*1.8,t*3.));
 float stripe=glow(n.x-.34*n.y+.23*sin(21.*screen.y+2.*t),.1);
 float horizon=glow(n.y+.31*n.x-.43+.19*sin(31.*screen.x+3.*swirls),.078);
 float thickness=smoothstep(.13,.82,lens.z);
 vec3 c=scene*(.94-.62*rim)+aqua*(.015+.07*rim+.095*thickness)+ice*.047*lens.z*swirls;
 c+=ice*stripe*(.03+.25*rim)*swirls+moon*horizon*(.17+.56*rim);
 c+=moon*(sparkle*1.14+.55*edge+.19*pow(rim,4.));
 c+=aqua*caustic(screen+.012*n.xy+vec2(0.,.08*t))*.42*thickness;
 return mix(scene,c,strength*smoothstep(.062,.17,lens.z));
}
vec3 plate(vec2 p,float wet,vec3 bg){
 // Intersect a perspective camera ray with front and back of a rounded crystal slab.
 vec3 cam=vec3(0.,0.,2.6);
 vec3 v=vec3(p,-cam.z);
 mat3 inv=transpose(axes);
 vec3 eye=inv*(cam-origin),dir=inv*v;
 vec2 q=eye.xy-dir.xy*(eye.z/dir.z);
 vec2 back=q-dir.xy*(.029/dir.z);
 vec2 size=vec2(.262,.392);
 float f=rect(q,size,.028),b=rect(back,size,.028);
 float dist=min(f,b);
 if(dist>.071)return bg;
 float m=cover(dist);
 float e=-f;
 vec2 k=abs(q)-size+.028;
 vec2 norm=sign(q)*normalize(max(k,vec2(0.))+.00005);
 if(max(k.x,k.y)<0.)norm=sign(q)*(k.x>k.y?vec2(1,0):vec2(0,1));
 float s=q.x*1.8+q.y*1.28;
 float h1=sin(16.*s+1.38*t+norm.y*3.);
 float h2=sin(33.*s-1.29*t);
 float band=pow(sat(.51+.44*h1+.21*h2),4.);
 float corner=abs(norm.x*norm.y)*2.;
 float light=.3+.36*h1+.23*h2+corner*.5;
 vec3 tint=mix(ice,aqua,wet*.86);
 float rays=caustic(p+vec2(.084,-.17)*wake(p.x));
 vec3 c=vec3(.026,.043,.055)+.024*ice*noise(q*5.)+glow(e,.02)*ice*.14;
 c+=ice*(glow(q.x+q.y*.23+.17*sin(t*.77),.078)*.062+glow(s-.23,.10)*.037);
 c+=wet*(vec3(.0,.085,.112)+aqua*(rays*.86+light*.056));
 vec2 cursor=p-hand.xy;
 float radius=length(cursor);
 vec3 reflected=ice*.19*glow(radius,.079)+aqua*.095*glow(cursor.x-.42*cursor.y,.042)*glow(radius,.17);
 c+=reflected*hand.z;
 vec3 filmLens=lensAt(screen,1);
 float filmAlpha=(1.-wet)*smoothstep(-.001,.007,e);
 c=engrave(q+.033*filmLens.xy*filmAlpha,c,max(wet,filmLens.z),light);
 // Polished crown, occluded sidewall and a pair of reflected strip lights.
 float shell=1.-smoothstep(.009,.021,e);
 vec3 edge=tint*(.072+.35*band+.19*light);
 edge+=moon*(.24+.95*band+.46*corner)*glow(e-.001,.0016);
 edge+=ice*(.36+.85*band)*glow(e-.010,.0012);
 edge+=tint*(.2+.76*wet)*glow(b+.002,.0021);
 edge+=ice*(.31+.57*band)*glow(dist+.001,.0012);
 edge+=vec3(1.,.72,.47)*glow(e-.004,.00073)*(.3+.5*band);
 edge+=aqua*wet*rays*.83;
 edge+=moon*corner*(.23+.26*sin(e*615.+s*27.));
 edge+=vec3(.74,.94,1.)*band*glow(e-.007,.0026)*.6;
 edge+=vec3(.0,.62,1.)*band*glow(dist,.008)*.36;
 edge+=hand.z*moon*glow(radius,.07)*.89;
 c=mix(c,edge,shell);
 // Sparse stationary contact beads, registered to the crystal face.
 vec2 seed=q*vec2(19.,14.);
 vec2 cell=floor(seed);
 vec2 bead=fract(seed)-.5+.26*sin(cell*3.71);
 bead.x*=.76;
 float beadSize=.018+.056*hash(cell+7.);
 float rim=length(bead)/beadSize;
 float sparkle=glow(length(bead/beadSize-vec2(-.37,.47)),.28);
 float drops=step(.78,hash(cell))*(1.-wet)*smoothstep(.012,.055,e);
 c+=drops*ice*(.28*glow(rim-1.,.23)+.88*sparkle);

 c=mix(bg,c,m);
 c+=tint*(.31+wet*.15)*glow(dist,.007)*band;
 c+=moon*glint(q-vec2(.114+.051*sin(t*.68),.389));
 c+=aqua*glint(q-vec2(-.261,.205+.091*cos(t*.62)));
 c+=moon*glint(q-vec2(.257,-.253+.072*sin(t*.7)));
 return c;
}
// Find the nearest section of the curved water ribbon. The slope correction
// measures the distance to a tapered segment, so the silhouette stays smooth.
vec3 sheet(vec2 p){
 vec3 result=vec3(2.,0.,0.);
 vec4 a=spine[0];
 for(int i=1;i<=16;i++){
  vec4 b=spine[i],v=b-a;
  vec2 w=p-a.xy;
  float len=max(v.w,.00001);
  vec2 axis=v.xy/len;
  float across=dot(w,vec2(-axis.y,axis.x));
  float slope=clamp(v.z/len,-.98,.98);
  float u=sat((dot(w,axis)+slope*abs(across)*inversesqrt(1.-slope*slope))/len);
  vec4 local=mix(a,b,u);
  float dist=length(p-local.xy)-local.z;
  if(dist<result.x)result=vec3(dist,local.w,across);
  a=b;
 }
 return result;
}
// Aerate just the outward face of a folding lip. Follow the curve and
// carry broken patches of foam toward the tip instead of outlining the wave.
vec3 whitewater(vec3 color,vec2 p,vec3 flow,float pull){
 vec4 tip=spine[16];
 float reach=tip.x-spine[0].x;
 float arc=flow.y/max(tip.w,.001);
 float breaking=pull*smoothstep(.055,.25,abs(reach))*smoothstep(.48,.87,arc);
 if(breaking<.001 || abs(flow.x)>.068)return color;
 float side=flow.z*sign(reach);
 float front=smoothstep(-.009,.024,side)+smoothstep(.96,1.,arc)*.85;
 vec2 uv=vec2(flow.y+sign(reach)*(p.x-tip.x)*.39-.23*t,flow.x-.054*t);
 float foamMass=detail(uv*vec2(29.,68.));
 float froth=detail(uv*vec2(145.,214.)+foamMass*1.8);
 float grain=noise(p*514.+2.3*t);
 float ridge=flow.x-.007-.022*(foamMass-.5);
 float edge=1.-smoothstep(.002,.012+.015*foamMass,abs(ridge));
 float airy=smoothstep(.37,.67,froth*.62+grain*.23+foamMass*.25);
 float specks=smoothstep(.7,.88,.52*froth+.48*grain)*glow(ridge,.025);
 float alpha=breaking*min(1.,front)*(.85*edge*airy+.83*specks);
 return mix(color,mix(ice,moon,.32+grain*.67),sat(alpha));
}
void main(){
 vec2 p=screen;
 float dy=p.y-level(p.x,0.);
 float surface=dy;
 vec3 flow=vec3(1.,0.,0.);
 float pull=0.;
 if(held>0. && dy>-.28 && p.x>min(spine[0].x,spine[16].x)-.35 && p.x<max(spine[0].x,spine[16].x)+.35){
  flow=sheet(p);
  // Smooth union at the foot eliminates the old horizontal waterline.
  // The high, drained parts of the crest recede before its root.
  float edge=flow.x+(1.-held)*.24+collapse*smoothstep(.0,.22,flow.y);
  float k=.095;
  float blend=sat(.5+.5*(surface-edge)/k);
  float joined=mix(surface,edge,blend)-k*blend*(1.-blend);
  dy=mix(surface,joined,held*smoothstep(-.28,-.14,surface));
  pull=held*blend*smoothstep(-.075,.07,surface);
 }
 float wet=1.-smoothstep(-.004,.002,dy);
 float ca=caustic(p+vec2(.04,-.2)*wake(p.x));
 float falloff=mix(exp(-18.*p.x*p.x-11.*dy*dy),.89,pull);
 vec3 bg=vec3(.002,.009,.015)*glow(p.x,.37);
 bg+=aqua*(ca*.51+.045)*wet*falloff;
 bg+=ice*.018*glow(dy,.032);
 float farLine=p.y-level(p.x,.76)-.018;
 bg=water(p,farLine,bg)*.59*(1.-pull)+bg*.59*pull;
 vec2 refractUV=p+wet*vec2(.003+.00072*sin(p.y*65.+t),-.009+.0008*sin(34.*p.x-t));
 refractUV+=vec2(.009,.026)*glow(dy,.02)*(noise(p*65.+t)-.5);
 if(splashed)bg=filmLight(bg,lensAt(p,0),.63);
 vec3 c=plate(refractUV,wet,bg);
 vec2 uv=p;
 if(pull>.001){
  float s=flow.y-.37*t;
  float lateral=mix(flow.z,dy,.32);
  float ripple=detail(vec2(lateral*51.+1.25*sin(13.*s),9.*s));
  float stream=noise(vec2(lateral*122.+1.7*ripple,15.*s));
  float sheen=pow(sat(stream*1.17-.13),5.)*smoothstep(.01,.045,-dy);
  float filaments=glow(ripple-.54,.033)*(.3+.7*noise(27.*p-t));
  c+=wet*pull*(aqua*(.035+.25*filaments+.18*ripple*ripple+.34*sheen)+ice*glow(dy+.045,.007)*.18);
  dy+=pull*((ripple-.5)*.016+.32*dy);
  uv.x+=pull*(.24*flow.y+.006*sin(s*37.));
 }
 c=water(uv,dy,c);
 if(pull>.01)c=whitewater(c,p,flow,pull*(1.-smoothstep(.0,.04,collapse)));
 if(splashed)c=filmLight(c,lensAt(p,1),1.-smoothstep(.0,.044,-surface));
 c*=1.-smoothstep(mix(.294,.472,smoothstep(.16,.68,t)),.5,abs(p.y));
 c+=.009*(hash(gl_FragCoord.xy)-.5);
 outColor=vec4(c,1.);
}`;
const dropsVS=`#version 300 es
layout(location=0) in vec4 bead;
layout(location=1) in vec2 props;
out vec2 style;
void main(){
 gl_Position=vec4(bead.x/.75,bead.y*2.,0.,1.);
 gl_PointSize=bead.z;
 style=vec2(bead.w,props.x);
}`;
const dropsFS=`#version 300 es
precision highp float;
in vec2 style;
out vec4 outColor;
void main(){
 vec2 q=gl_PointCoord*2.-1.;
 float d=length(q);
 float a=style.x;
 vec3 c=vec3(.75,.91,1.);
 if(style.y>0.){
  float thin=q.x+.34*q.y;
  a*=exp(-thin*thin*240.)*(1.-d)*1.9;
 }else{
  a*=1.-smoothstep(.72,1.,d);
  float light=1.-smoothstep(.0,.4,length(q-vec2(.32,-.44)));
  float rim=pow(max(d,0.),3.)*(1.2+.56*sin(q.y*5.));
  c*=.046+rim*1.95+light*1.8;
 }
 outColor=vec4(c,max(a,0.));
}`;
function createRain(canvas){
 const gl=canvas.getContext('webgl2',{antialias:false,alpha:false,preserveDrawingBuffer:true});
 if(!gl)throw Error('WebGL 2 unavailable');
 function make(vs,fs){
  const program=gl.createProgram();
  for (const [type,src] of [[gl.VERTEX_SHADER,vs],[gl.FRAGMENT_SHADER,fs]]){
    const sh=gl.createShader(type);gl.shaderSource(sh,src);gl.compileShader(sh);
    if(!gl.getShaderParameter(sh,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(sh));
    gl.attachShader(program,sh);
  }
  gl.linkProgram(program);
  if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(program));
  return program;
 }
 const main=make(sceneVS,sceneFS),beads=make(dropsVS,dropsFS);
 const uploadFilm=waterFilm(gl);
 const u=Object.fromEntries(['collapse','splashed','px','t','origin','axes','bars','hand','heights[0]','held','spine[0]'].map(x=>[x,gl.getUniformLocation(main,x)]));
 const batch=gl.createVertexArray();gl.bindVertexArray(batch);
 const buffer=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,buffer);
 for (const i of [0,1]){
  gl.enableVertexAttribArray(i);gl.vertexAttribPointer(i,i?2:4,gl.FLOAT,false,24,i*16);
 }
 gl.blendFunc(gl.SRC_ALPHA,gl.ONE_MINUS_SRC_ALPHA);
 let seed=71231;
 const rand=()=>((seed=seed*16807%2147483647)/2147483647);
 const seeds=Array.from({length:700},()=>[rand(),rand(),rand(),rand(),rand()]);
 const data=new Float32Array(6*(seeds.length+160));
 const {cos,sin,exp,max,min,abs}=Math;
 function smooth(a,b,t){const f=min(max((t-a)/(b-a),0),1);return f*f*(3-2*f)}
 function render(t,gesture){
  const age=t-.575,s=max(age,0);
  const pose=documentPose(t,gesture);
  gl.bindVertexArray(null);gl.disable(gl.BLEND);gl.useProgram(main);
  gl.viewport(0,0,canvas.width,canvas.height);
  if(gesture){
   gl.uniform1i(u.splashed,uploadFilm(gesture.contact,pose));
   gl.uniform4fv(u['heights[0]'],gesture.level);
   gl.uniform1f(u.held,gesture.crest.strength);
   const crest=gesture.crest;
   gl.uniform1f(u.collapse,.185*(1-crest.retained)*smooth(.03,.32,crest.flight));
   if(gesture.crest.strength>0)gl.uniform4fv(u['spine[0]'],gesture.crest.spine);
   gl.uniform3f(u.hand,gesture.x,gesture.y,gesture.shine);
  }
  gl.uniformMatrix3fv(u.axes,false,pose.axes);
  gl.uniform3fv(u.origin,pose.origin);gl.uniform1f(u.px,1/canvas.height);gl.uniform1f(u.t,t);
  // Phase the three graphic masks independently, loosely following the bob.
  const reveal=(i)=>Math.max(smooth(0,1,gesture?.rinsed[i]||0),smooth(.05+i*.18,.4+i*.18,s)*(1-smooth(.56,.94,sin(s*2.1-i*2.1)) * smooth(2.,3.,s)));
  gl.uniform3f(u.bars,reveal(2),reveal(1),reveal(0));
  gl.drawArrays(gl.TRIANGLES,0,3);
  let n=0;
  function emit(x,y,diameter,opacity,rain=0){
   if(opacity<.01||abs(y)>.5||abs(x)>.73)return;
   data[n++]=x;data[n++]=y;data[n++]=max(1,diameter*canvas.height);
   data[n++]=opacity*(1-smooth(.4,.5,abs(y)))*(1-smooth(.49,.71,abs(x)));data[n++]=rain;data[n++]=0;
  }
  seeds.forEach(([a,b,c,d,e],i)=>{
   const dir=i%2?1:-1;
   if(i<165){
    const yy=.5-((a+t*(.43+.38*d))%1);
    emit((b-.5)*1.6+yy*.34,yy,.012+c*.043,(.06+.22*e)*smooth(-.055,.044,yy),1);
   }else if(i<425){
    // Initial crown. Each bead leaves the two contact points on a ballistic arc.
    const dt=age-.235*a;
    if(dt<0)return;
    const xx=.02+dir*(.215+.04*b+(.12+.69*c)*dt);
    const yy=-.06+(.69+.96*d)*dt-2.38*dt*dt;
    emit(xx,yy,.003+.015*e**4,smooth(-.07,.018,yy)*.94);
   }else if(i<535){
    const dt=(t*(.52+.46*a)+b)%1;
    const xx=dir*(.236+.21*c+.082*dt);
    const yy=-.047+.029*sin(6.4*xx-.97*t)+(.138+.21*e)*dt-.54*dt*dt;
    emit(xx,yy+(gesture?.level[Math.round(106*(xx+.75))]||0),.004+.013*d**5,.74*smooth(0,.14,dt)*(1-smooth(.27,.64,dt))*smooth(.1,.45,age));
   }else{
    const f=(a+t*(.1+.17*b))%1;
    const yy=-.405+.35*f;
    const xx=dir*(.237+.12*d)+.18*yy+.009*sin(f*7+c*5);
    emit(xx,yy,.002+.011*e**6,.68*sin(f*Math.PI)*smooth(.07,.66,age));
   }
  });
  if(gesture)for(const b of gesture.beads){
   emit(b.x,b.y,b.size,.95*(1-smooth(.55,1,b.age/b.life)));
  }
  gl.enable(gl.BLEND);gl.useProgram(beads);gl.bindVertexArray(batch);
  gl.bufferData(gl.ARRAY_BUFFER,data.subarray(0,n),gl.DYNAMIC_DRAW);
  gl.drawArrays(gl.POINTS,0,n/6);
 }
 return render;
}
