// This guided demo maps example prompts to the same four switches as
// the invoice. Only the native app runs a model. No user input is sent.
const fields=[...document.querySelectorAll('.detail')];
const prompts=[...document.querySelectorAll('.prompts button')];
const names=['name','street address','email','account number'];
const changes=[];
let mask=0;

function suggestions(){
 // Follow-ups depend on the latest request or manual adjustment.
 if(mask===0)return [['Keep only the name visible',14],['Redact the billing details',7]];
 if(mask===15)return [['Show the name again',14],['Keep the billing details visible',8]];
 const options=[];
 if(mask&1)options.push(['Keep the name visible',mask&~1]);
 if(!(mask&8))options.push(['Hide the account number too',mask|8]);
 if(mask&4)options.push(['Show the email again',mask&~4]);
 if(!(mask&1))options.push(['Hide the name too',mask|1]);
 if(mask&8)options.push(['Show the account number',mask&~8]);
 if(!(mask&4))options.push(['Redact the email too',mask|4]);
 return options.slice(0,2);
}
function describe(bits){
 return new Intl.ListFormat('en',{type:'conjunction'}).format(names.filter((_,i)=>bits&(1<<i)));
}
function updateSample(request='',reply='I found four details. Which should I redact?'){
 fields.forEach((field,i)=>field.setAttribute('aria-pressed',Boolean(mask&(1<<i))));
 const count=fields.filter(field=>field.getAttribute('aria-pressed')==='true').length;
 $('#status').textContent=count+' of 4 details redacted';
 const link=$('#download');
 // The offline bundle embeds the same exports that the site serves on demand.
 link.href=typeof invoices==='undefined'?'samples/invoice-'+mask+'.pdf':
  'data:application/pdf;base64,'+invoices[mask];
 link.download='North-Pier-Invoice'+(mask?'-redacted':'')+'.pdf';
 $('#redact').disabled=mask===15;
 $('#reset').disabled=$('#undo').disabled=changes.length===0;
 $('#request').textContent=request;
 $('#request').hidden=!request;
 $('#reply').textContent=reply;
 suggestions().forEach(([text,next],i)=>{
  prompts[i].textContent=text;
  prompts[i].onclick=()=>{
   change(next,text);
   // In the stacked layout, bring the result into view without scrolling
   // the request offscreen. Leave manual edits and desktop scroll alone.
   if(!matchMedia('(max-width:760px)').matches)return;
   const chatTop=$('.chat').getBoundingClientRect().top;
   const invoiceEnd=$('.sheet').getBoundingClientRect().bottom;
   const offset=Math.min(chatTop-12,invoiceEnd-innerHeight+14);
   if(offset>1)window.scrollBy({top:offset,behavior:running&&!reduce.matches?'smooth':'instant'});
  };
 });
 if(request&&running&&!reduce.matches&&$('#exchange').animate){
  $('#exchange').animate([{opacity:.2,transform:'translateY(5px)'},{opacity:1,transform:'translateY(0)'}],{duration:235,easing:'ease-out'});
 }
}
function change(next,request){
 const hide=next&~mask,show=mask&~next;
 changes.push(mask);
 mask=next;
 const reply=[hide?'Redacted the '+describe(hide)+'.':'',show?'Restored the '+describe(show)+'.':''].filter(Boolean).join(' ');
 updateSample(request,reply);
}
fields.forEach((field,i)=>field.onclick=()=>change(mask^(1<<i),''));
$('#redact').onclick=()=>change(15,'Redact all');
$('#undo').onclick=()=>{
 if(!changes.length)return;
 mask=changes.pop();
 updateSample('','Undid the last change.');
};
$('#reset').onclick=()=>{mask=0;changes.length=0;updateSample()};
updateSample();
