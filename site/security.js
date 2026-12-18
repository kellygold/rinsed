// Keep native disclosure and keyboard behavior. Only delay closing while
// the visible height shrinks. Repeated presses start from the current frame.
for(const item of document.querySelectorAll('.questions details')){
 const title=item.querySelector('summary'),answer=item.querySelector('.answer');
 let motion=null;
 function finish(open){
  motion?.cancel();
  motion=null;
  item.open=open;
  item.classList.remove('closing');
 }
 title.addEventListener('click',event=>{
  if(event.defaultPrevented||!answer.animate||reduce.matches||!running)return;
  event.preventDefault();
  const open=!item.open||item.classList.contains('closing');
  const height=item.open?answer.getBoundingClientRect().height:0;
  const alpha=item.open?getComputedStyle(answer).opacity:0;
  const shift=item.open?getComputedStyle(answer).transform:'translateY(-5px)';
  motion?.cancel();
  item.open=true;
  item.classList.toggle('closing',!open);
  motion=answer.animate([
   {height:height+'px',opacity:alpha,transform:shift,overflow:'hidden'},
   {height:open?answer.scrollHeight+'px':'0px',opacity:open?1:0,
    transform:open?'none':'translateY(-5px)',overflow:'hidden'}
  ],{fill:'both',duration:open?340:235,easing:open?'cubic-bezier(.2,.78,.22,1)':'cubic-bezier(.4,0,.2,1)'});
  const current=motion;
  current.onfinish=()=>{if(current===motion)finish(open)};
 });
 reduce.addEventListener('change',()=>{if(motion)finish(!item.classList.contains('closing'))});
}

// Leave all seven native disclosures accessible without JavaScript.
const topics=document.querySelector('.topics');
const tabs=[...topics.querySelectorAll('[role="tab"]')];
const panels=tabs.map(tab=>document.getElementById(tab.getAttribute('aria-controls')));
function selectTopic(index,animate=false){
 const panel=panels[index];
 const changed=panel.hidden;
 tabs.forEach((tab,i)=>{
  tab.tabIndex=i===index?0:-1;
  tab.setAttribute('aria-selected',i===index);
  panels[i].hidden=i!==index;
 });
 topics.classList.toggle('privacy',index===1);
 if(changed&&animate&&running&&!reduce.matches&&panel.animate){
  panel.animate([{opacity:.32,transform:'translateY(4px)'},{opacity:1,transform:'none'}],{duration:220,easing:'ease-out'});
 }
}
tabs.forEach((tab,i)=>{
 panels[i].setAttribute('role','tabpanel');
 panels[i].setAttribute('aria-labelledby',tab.id);
 tab.addEventListener('click',()=>selectTopic(i,true));
 tab.addEventListener('keydown',event=>{
  const next={ArrowLeft:(i+tabs.length-1)%tabs.length,ArrowRight:(i+1)%tabs.length,Home:0,End:tabs.length-1}[event.key];
  if(next===undefined)return;
  event.preventDefault();
  selectTopic(next,true);
  tabs[next].focus();
 });
});
function openLinkedAnswer(){
 const target=document.getElementById(location.hash.slice(1));
 if(!target?.matches('.questions details'))return;
 const panel=target.parentElement;
 const hidden=panel.hidden;
 selectTopic(panels.indexOf(panel));
 for(const item of panel.querySelectorAll('details'))item.open=item===target;
 if(hidden)target.scrollIntoView({block:'center'});
}
topics.hidden=false;
selectTopic(0);
window.addEventListener('hashchange',openLinkedAnswer);
openLinkedAnswer();
