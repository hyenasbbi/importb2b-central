import {test} from 'node:test';
import assert from 'node:assert/strict';
import {setupPdfBuilder} from './helpers/pdf-builder.mjs';
const variant=(id,stock=1)=>({id,variant_name:'XL',price_ars:45000,sale_price_ars:31500,stock:{available:stock},wholesale_tiers:{wholesale_6_ars:40500,wholesale_12_ars:38000,wholesale_36_ars:34500}});
const products=[{id:'shirt',name:'Alemania remixed 2006',category:'Camisetas',variants:[variant('xl'),variant('m',0)]},{id:'hidden',name:'Oculto',category:'Camisetas',catalog_visible:false,variants:[variant('other')]}];
const amounts={unit:'$ 45.000','6':'$ 40.500','12':'$ 38.000','36':'$ 34.500'};
for(const button of ['pdfClient','pdfReseller','pdfWholesale','pdfWholesaleList']){
 test(`${button} exports exactly the chosen tiers, including all four columns`,async()=>{
  const h=setupPdfBuilder(products);h.context.pdfSelected.add('shirt');await h.context.renderPdfBuilder();
  for(const tier of ['all','6','12','36','unit']){
   h.element('#pdfWholesaleTier').change({target:{value:tier}});
   await h.element('#'+button).click({currentTarget:h.element('#'+button)});
   const entries=h.docs.at(-1).textEntries;const text=entries.map(x=>x.text).join('\n');
   const expected=tier==='all'?Object.keys(amounts):[tier];
   for(const [key,price] of Object.entries(amounts))assert.equal(text.includes(price),expected.includes(key),`${button}/${tier}: ${price}`);
   assert.ok(!text.includes('$ 31.500'),'Retail promotions must not replace the original unit price');
   assert.ok(!text.includes('Sin stock'));assert.ok(!text.includes('Oculto'));
   assert.equal(h.alerts.length,0);assert.ok(h.saved.at(-1).endsWith('.pdf'));
   if(button!=='pdfWholesaleList')assert.deepEqual(Array.from(h.exported.at(-1).variants,v=>v.id),['xl']);
  }
 });
}
test('changing the selection updates preview and button labels without discarding title',async()=>{
 const h=setupPdfBuilder(products);await h.context.renderPdfBuilder();h.element('#pdfTitle').value='Título propio';
 h.element('#pdfWholesaleTier').change({target:{value:'all'}});
 assert.match(h.element('#pdfPriceSummary').textContent,/Unitario · x6 · x12 · x36/);
 assert.match(h.element('#price-shirt').innerHTML,/40\.500/);assert.match(h.element('#price-shirt').innerHTML,/34\.500/);
 assert.equal(h.element('#pdfTitle').value,'Título propio');assert.match(h.element('#pdfClient').textContent,/Todas/);
 h.context.pdfSelected.add('shirt');await h.context.renderPdfBuilder();
 h.element('#pdfWholesaleTier').change({target:{value:'12'}});
 await h.element('#pdfClient').click();assert.match(h.saved.at(-1),/Lista-x12-/);
});
test('without photos, native sharing receives the PDF with all requested prices',async()=>{
 let shared;const h=setupPdfBuilder(products,{navigator:{canShare:()=>true,share:async payload=>{shared=payload}}});
 h.context.pdfWholesaleTier='all';await h.context.renderPdfBuilder();
 await h.element('#pdfWholesaleList').click({currentTarget:h.element('#pdfWholesaleList')});
 assert.equal(shared.files[0].name,'IMPORTB2B-Mayorista-all-sin-fotos.pdf');assert.equal(h.saved.length,0);
 const text=h.docs[0].textEntries.map(x=>x.text).join(' ');for(const price of Object.values(amounts))assert.ok(text.includes(price));
});
test('the selected tier is captured before loading WhatsApp settings',async()=>{
 let resolve;const h=setupPdfBuilder(products,{settings:()=>new Promise(r=>{resolve=r})});
 h.context.pdfWholesaleTier='all';await h.context.renderPdfBuilder();
 const pending=h.element('#pdfWholesaleList').click({currentTarget:h.element('#pdfWholesaleList')});
 h.element('#pdfWholesaleTier').change({target:{value:'unit'}});resolve({whatsapp_number:'5493420000000'});await pending;
 assert.match(h.saved[0],/-all-/);assert.ok(h.docs[0].textEntries.some(x=>x.text==='$ 34.500'));
});
test('missing wholesale prices never silently become unit prices',()=>{
 const h=setupPdfBuilder(products),v={price_ars:45000};
 assert.equal(h.context.pdfPrice(v,'6'),'Consultar');assert.equal(h.context.pdfPrice(v,'unit'),'$ 45.000');
 assert.throws(()=>h.context.pdfProductPrices({variants:[v]},'invalid'),/lista de precios válida/);
});
