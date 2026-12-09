import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const source=readFileSync(new URL('../../assets/js/app.js',import.meta.url),'utf8');
class RecordingPDF {
  constructor(){this.textEntries=[];this.page=1;}
  addPage(){this.page++;}
  text(text,x,y,options){this.textEntries.push({text:Array.isArray(text)?text.join(' '):text,x,y,options,page:this.page});}
  textWithLink(...args){this.text(...args);}
  splitTextToSize(text){return [String(text)];}
  output(){return new Blob(['PDF test']);}
}
for(const name of ['setFont','setFontSize','setTextColor','setFillColor','rect','roundedRect','setDrawColor','line','setLineWidth','addImage'])RecordingPDF.prototype[name]=function(){};
export function setupPdfBuilder(products,{PDF=RecordingPDF,navigator={},settings=async()=>({whatsapp_number:'5493420000000'})}={}){
  let elements={},html='',loads=0;const docs=[],saved=[],alerts=[],exported=[];
  const element=id=>elements[id]??=({id:id.replace(/^#/,''),value:'',checked:false,disabled:false,textContent:'',innerHTML:'',style:{},dataset:{},classList:{toggle(){}},focus(){},setSelectionRange(){},setAttribute(){},remove(){},addEventListener(event,handler){this[event]=handler}});
  const document={activeElement:{},body:{appendChild(){}},createElement:()=>({...element('#progress')}),querySelectorAll:selector=>selector==='[data-pdf-prices]'?Object.values(elements).filter(x=>x.dataset.pdfPrices):[]};
  const content={set innerHTML(value){
    html=value;elements={};
    for(const [,tag,id] of value.matchAll(/<(?:input|button)\b([^>]*\bid="([^"]+)"[^>]*)>/g)){
      const el=element('#'+id);el.value=tag.match(/\bvalue="([^"]*)"/)?.[1]||'';el.checked=/\bchecked\b/.test(tag);el.disabled=/\bdisabled\b/.test(tag);
    }
    for(const [,id,options] of value.matchAll(/<select\b[^>]*id="([^"]+)"[^>]*>([\s\S]*?)<\/select>/g)){
      const opts=[...options.matchAll(/<option\b([^>]*)>(.*?)<\/option>/g)];const chosen=opts.find(x=>/\bselected\b/.test(x[1]))||opts[0];element('#'+id).value=chosen?.[1].match(/value="([^"]*)"/)?.[1]||'';
    }
    for(const [,id] of value.matchAll(/data-pdf-prices="([^"]+)"/g))element('#price-'+id).dataset.pdfPrices=id;
  }};
  const context=vm.createContext({
    pdfSearch:'',pdfCategory:'',pdfSize:'',pdfOnlyStock:true,pdfSelected:new Set(),pdfWholesaleTier:'6',pdfExactStock:false,pdfTitle:'CATÁLOGO MAYORISTA',pdfSubtitle:'Stock disponible',pdfRenderVersion:0,pdfCatalogCache:null,currentView:'pdfs',
    DB:{categories:async()=>[...new Set(products.map(p=>p.category))],pdfCatalogProducts:async()=>{loads++;return products},catalogSettings:settings},
    content,document,$:element,navigator,File,Blob,console,encodeURIComponent,
    setTimeout:fn=>{fn();return 1},
    esc:x=>String(x).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/"/g,'&quot;'),number:x=>String(x),money:x=>'$ '+Number(x).toLocaleString('es-AR'),alert:x=>alerts.push(x),
    window:{jspdf:{jsPDF:class extends PDF {constructor(...args){super(...args);docs.push(this)}save(name){saved.push(name)}}}},
    loadPdfLogo:async()=>null,imageToData:async()=>{throw new Error('No image in test fixture')}
  });
  vm.runInContext(source.slice(source.indexOf('  const pdfTierLabels'),source.indexOf("  let wholesaleSearch")),context);
  vm.runInContext(source.slice(source.indexOf('  function pdfVariantSizes'),source.indexOf('  async function loadPdfLogo')),context);
  // Capture the real compact-renderer payload while retaining its PDF output.
  context.exported=exported;
  vm.runInContext('const renderProduct=drawPdfCompactProduct;drawPdfCompactProduct=async(...args)=>{exported.push(args[1]);return renderProduct(...args)};',context);
  return {context,element,docs,saved,alerts,exported,get html(){return html},get loads(){return loads}};
}
