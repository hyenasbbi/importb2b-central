import assert from 'node:assert/strict';
import {setupPdfBuilder} from './helpers/pdf-builder.mjs';
const variant=(id,name,available,attributes={})=>({id,variant_name:name,stock:{available},attributes,price_ars:45000});
const products=[
  {id:'a',name:'Alemania',category:'Camisetas',variants:[variant('al','L',2),variant('axl','XL',3),variant('am','M',0)]},
  {id:'b',name:'Liverpool',category:'Camisetas',variants:[variant('bxl','XL',4)]},
  {id:'c',name:'Argentina',category:'Camisetas',variants:[variant('cl','Talle L',0),variant('cm','M',1)]},
  {id:'d',name:'Short',category:'Shorts',variants:[variant('dl','Negro',1,{talle:'L'})]},
  {id:'e',name:'Oculto',category:'Camisetas',catalog_visible:false,variants:[variant('el','L',1)]}
];
const harness=setupPdfBuilder(products);
const {context,element,exported,saved}=harness;
Object.assign(context,{pdfCategory:'Camisetas',pdfExactStock:true,pdfTitle:'Mi catálogo',pdfSubtitle:'Talles disponibles'});
const result=options=>JSON.parse(JSON.stringify(context.filterPdfProducts(products,options)));
assert.deepEqual(result({search:'L',category:'Camisetas'}).map(p=>p.id),['a']);
assert.deepEqual(result({search:'talle L',category:'Camisetas'})[0].variants.map(v=>v.id),['al']);
assert.deepEqual(result({size:'L',category:'Camisetas',onlyStock:false}).map(p=>p.id),['a','c']);
assert.deepEqual(result({size:'L',category:'Shorts'}).map(p=>p.id),['d']);
assert.deepEqual(result({search:'XL',category:'Camisetas'}).map(p=>p.id),['a','b']);
assert.equal(result({search:'inexistente'}).length,0);
assert.deepEqual(result({search:'Alemania'})[0].variants.map(v=>v.id),['al','axl']);
assert.deepEqual(result({search:'L',size:'XL'}),[]);
await context.renderPdfBuilder();
assert.match(harness.html,/3 visibles/);
element('#pdfSearch').input({target:{value:'L'}});
await Promise.resolve();await Promise.resolve();
assert.match(harness.html,/1 visibles/);assert.doesNotMatch(harness.html,/<b>Liverpool<\/b>/);
assert.match(harness.html,/2 disponibles · 1 variantes · L/);
assert.match(harness.html,/id="pdfExactStock" type="checkbox" checked/);
assert.match(harness.html,/value="Mi catálogo"/);
assert.equal(harness.loads,1,'Typing must filter locally without fetching stock again');
context.pdfSelected.add('b'); // Previously selected hidden XL product must not leak into PDF.
element('#pdfSelectAll').click();
await Promise.resolve();await Promise.resolve();
element('#pdfTitle').value='Mi catálogo';element('#pdfSubtitle').value='Talle L';element('#pdfExactStock').checked=true;
await element('#pdfClient').click();
assert.deepEqual(exported.map(p=>p.id),['a']);
assert.deepEqual(Array.from(exported[0].variants,v=>v.id),['al']);
assert.equal(saved.length,1);
console.log('PASS: exact L vs XL, stock/category/attributes, live search, preserved settings, selection and actual PDF export payload');
