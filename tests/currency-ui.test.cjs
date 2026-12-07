const {test}=require('node:test');
const assert=require('node:assert/strict');
const vm=require('node:vm');
const fs=require('node:fs');
const app=fs.readFileSync('assets/js/app.js','utf8');
const helper=app.slice(app.indexOf('  const moneyExact='),app.indexOf('  function openSettlementLiquidation'));
function setup(target,options){
  const nodes=new Map();
  const $=key=>{if(!nodes.has(key))nodes.set(key,{value:'',innerHTML:'',classList:{toggle(name,state){this[name]=state;}}});return nodes.get(key);};
  $('#pAmount').value=String(target);$('#pMethod').value='transferencia';$('#pHolder').value='nahuel';$('#pRate').value='1500';
  const context=vm.createContext({$,Number,Math,target,options,number:String});
  vm.runInContext(helper+'\nthis.state=bindCurrencyPayment("p",target,options);',context);
  return {$,state:context.state};
}
test('USDT collection previews the ARS balance and retains entered amount on quote change',()=>{
 const {$,state}=setup(390000);$('#pMethod').value='usdt';$('#pMethod').onchange();assert.equal($('#pAmount').value,'260.0000');
 $('#pAmount').value='100';$('#pAmount').oninput();assert.equal(state().ars,150000);assert.equal(state().valid,true);assert.match($('#pPreview').innerHTML,/240\.000,00/);
 $('#pRate').value='1600';$('#pRate').oninput();assert.equal(state().amount,100);assert.equal(state().ars,160000);
 assert.equal($('#pRateLabel').classList.hidden,false);assert.equal($('#pAmount').step,'0.0001');
 $('#pMethod').value='efectivo';$('#pMethod').onchange();assert.equal(state().amount,390000);assert.equal(state().rate,null);assert.equal($('#pRateLabel').classList.hidden,true);
});
test('zero rate, invalid amount and overpayment are blocked',()=>{
 const {$,state}=setup(390000);$('#pMethod').value='usdt';$('#pMethod').onchange();
 $('#pRate').value='0';assert.equal(state().valid,false);$('#pRate').value='NaN';assert.equal(state().valid,false);
 $('#pRate').value='1500';$('#pAmount').value='261';assert.equal(state().valid,false);
 $('#pAmount').value='-1';assert.equal(state().valid,false);
});
test('settlement preview exposes deductions and a negative difference',()=>{
 const {$,state}=setup(100000,{settlement:true,gross:120000});$('#pMethod').value='usdt';$('#pMethod').onchange();$('#pRate').value='1600';$('#pAmount').value='60';$('#pAmount').oninput();
 assert.equal(state().ars,96000);assert.match($('#pPreview').innerHTML,/24\.000,00/);assert.match($('#pPreview').innerHTML,/negative/);assert.match($('#pPreview').innerHTML,/-\$\s*4\.000,00/);
});
test('suggested full amount never exceeds the receivable after rounding',()=>{
 for(const rate of [1379.99,1750,1603.1267,2111.1111]){const {$,state}=setup(390000.23);$('#pMethod').value='usdt';$('#pRate').value=String(rate);$('#pMethod').onchange();assert.equal(state().valid,true);assert.ok(state().ars<=390000.23);}
});
const summary=app.slice(app.indexOf('  function renderPurchaseAccordions'),app.indexOf('  function renderWebOrderAccordions'));
function renderOrder(extra){const c=vm.createContext({esc:String,number:String,money:String,purchaseStatusPill:()=>'<span>Pedido</span>',renderOrderItem:()=>'',rows:[{id:1,order_number:1,items:[{quantity:2,received_quantity:0}],payment_status:{total_ars:100,registered_ars:0,movement_ars:0},shipping_usdt:5,investment_usd:15,...extra}]});vm.runInContext(helper+'\n'+summary+'\nthis.html=renderPurchaseAccordions(rows);',c);return c.html;}
test('shipping is only green for actual registered paid expenses',()=>{
 assert.match(renderOrder({}),/Envío · sin pago registrado/);assert.doesNotMatch(renderOrder({}),/✓ Envío pagado/);
 const paid=renderOrder({shipping_paid_ars:5000,extra_paid_ars:5000});assert.match(paid,/✓ Envío pagado/);assert.match(paid,/purchase-paid/);assert.match(paid,/✓ Pagado en Finanzas/);
});
test('batch action appears for pending units but not completed or historical stock',()=>{
 assert.match(renderOrder({}),/receive-order-batch/);
 assert.doesNotMatch(renderOrder({items:[{quantity:2,received_quantity:2}]}),/receive-order-batch/);
 assert.doesNotMatch(renderOrder({items:[{quantity:2,received_quantity:0,stock_link_status:'historical'}]}),/receive-order-batch/);
});

test('optional ten percent commission settles 60000 while showing a 54000 net',()=>{
 const {$,state}=setup(60000,{commission:true});assert.equal(state().commission.percent,0);assert.equal(state().commission.net,60000);
 $('#rcCommissionEnabled').checked=true;$('#rcCommissionPercent').value='10';$('#rcCommissionEnabled').onchange();
 assert.equal(state().valid,true);assert.equal(state().commission.feeArs,6000);assert.equal(state().commission.netArs,54000);
 assert.match($('#pPreview').innerHTML,/54\.000,00/);assert.match($('#pPreview').innerHTML,/6\.000,00/);assert.match($('#pPreview').innerHTML,/no genera otro egreso/);
 assert.match($('#pAmountLabel span').textContent,/Monto bruto/);
 $('#pAmount').value='30000';$('#pAmount').oninput();assert.equal(state().commission.netArs,27000);assert.match($('#pPreview').innerHTML,/30\.000,00/);
 $('#rcCommissionEnabled').checked=false;$('#rcCommissionEnabled').onchange();assert.equal(state().commission.netArs,30000);assert.equal(state().commission.percent,0);
});
test('USDT commission preserves the selected currency and invalid rates are rejected',()=>{
 const {$,state}=setup(60000,{commission:true});$('#pMethod').value='usdt';$('#pMethod').onchange();
 $('#rcCommissionEnabled').checked=true;$('#rcCommissionPercent').value='10';$('#rcCommissionEnabled').onchange();
 assert.equal(state().amount,40);assert.equal(state().commission.fee,4);assert.equal(state().commission.net,36);assert.equal(state().commission.netArs,54000);assert.match($('#pPreview').innerHTML,/36 USDT/);
 for(const percent of ['100','-1','NaN']){$('#rcCommissionPercent').value=percent;assert.equal(state().valid,false);}
});
test('history distinguishes net received, commission and debt applied',()=>{
 const start=app.indexOf('  function receivablePaymentDetail('),end=app.indexOf('  async function openReceivableHistory(',start);
 const c=vm.createContext({esc:String,number:String,safeDate:String,financeAuthorBadge:()=>'<span>Nahuel</span>'});
 vm.runInContext(helper+app.slice(start,end)+"this.html=receivablePaymentDetail({payment_method:'transferencia',amount:60000,ars_equivalent:60000,commission_percent:10,commission_ars:6000,net_amount:54000,net_ars:54000,commission_beneficiary:'Revendedor Emi'});",c);
 assert.match(c.html,/Neto recibido/);assert.match(c.html,/54\.000,00/);assert.match(c.html,/60\.000,00/);assert.match(c.html,/6\.000,00/);assert.match(c.html,/Revendedor Emi/);
});
