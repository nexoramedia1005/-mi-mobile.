(() => {
'use strict';
const $ = id => document.getElementById(id);
const fmt = n => new Intl.NumberFormat('ru-RU',{maximumFractionDigits:0}).format(Number(n)||0)+' ₽';
const esc = s => String(s ?? '').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const safe = s => { try { const u=new URL(s); return ['https:','http:'].includes(u.protocol)?u.href:'#'; } catch(e){return '#';} };
let data = {}, history = {snapshots:[]}, allListings = [];
const AI_KEY='ami2-ai-endpoint-v1';
const getSeller = x => x && typeof x.seller==='object' ? x.seller : {};
async function loadExtraData(){
  try{
    const [a,b]=await Promise.all([
      fetch('../data/avito-results.json',{cache:'no-store'}),
      fetch('../data/market-history.json',{cache:'no-store'})
    ]);
    if(a.ok) data=await a.json();
    if(b.ok) history=await b.json();
  }catch(e){ console.warn('AMI extra data:',e); }
  allListings=Array.isArray(data.listings)?data.listings:[];
  renderNiches(); renderSellers(); updateStatus();
}
function median(nums){
  const a=nums.filter(n=>Number.isFinite(Number(n))&&Number(n)>0).map(Number).sort((x,y)=>x-y);
  if(!a.length)return null;
  const m=Math.floor(a.length/2);
  return a.length%2?a[m]:(a[m-1]+a[m])/2;
}
function renderNiches(){
  const groups=new Map();
  allListings.forEach(x=>{
    const k=x.search_group||'other';
    if(!groups.has(k))groups.set(k,{key:k,name:x.search_name||k,prices:[],count:0});
    const g=groups.get(k);g.count++;if(Number(x.price)>0)g.prices.push(Number(x.price));
  });
  const snaps=Array.isArray(history.snapshots)?history.snapshots:[];
  const trendByKey=new Map();
  snaps.forEach(snapshot=>(snapshot.searches||[]).forEach(item=>{
    if(!trendByKey.has(item.key))trendByKey.set(item.key,[]);
    trendByKey.get(item.key).push({count:Number(item.unique_count)||0,date:snapshot.date});
  }));
  const kpis=[
    ['Категорий в данных',groups.size],
    ['Объявлений в выборке',allListings.length],
    ['Дней истории',snaps.length],
    ['Последнее обновление',data.generated_at?new Date(data.generated_at).toLocaleDateString('ru-RU'):'—']
  ];
  $('nicheKpis').innerHTML=kpis.map(x=>'<div class="card"><div class="metric-label">'+esc(x[0])+'</div><div class="metric">'+esc(x[1])+'</div></div>').join('');
  const rows=[...groups.values()].map(g=>{
    const trend=trendByKey.get(g.key)||[];
    const oldCount=trend.length>1?trend[0].count:null;
    const newCount=trend.length>1?trend[trend.length-1].count:null;
    const delta=oldCount===null?0:newCount-oldCount;
    const pct=oldCount>0?Math.round(delta/oldCount*100):null;
    const avg=median(g.prices);
    const label=pct===null?'Недостаточно истории':(delta>0?'Предложение выросло':delta<0?'Предложение снизилось':'Без изменения');
    const cls=pct>0?'warning':pct<0?'positive':'muted';
    return '<div class="panel"><div class="row between"><strong>'+esc(g.name)+'</strong><span class="tag">'+g.count+' в выборке</span></div><div class="kpi"><div><div class="metric-label">Медианная цена выборки</div><strong>'+(avg?fmt(avg):'—')+'</strong></div><div><div class="metric-label">Изменение объявлений</div><strong class="'+cls+'">'+(pct===null?'—':(pct>0?'+':'')+pct+'%')+'</strong></div><div><div class="metric-label">Сигнал</div><strong>'+label+'</strong></div></div><div class="smalltext">Сравнение первого и последнего сохранённого сбора именно этой категории (${trendByKey.get(g.key)?.length||0} наблюдений). Это динамика предложения, не продажи и не доказательство спроса.</div></div>';
  }).join('');
  $('nicheList').innerHTML=rows||'<div class="empty">Нет данных для анализа ниш. Запусти ежедневный сбор рынка.</div>';
}
function renderSellers(){
  const map=new Map();
  allListings.forEach(x=>{
    const s=getSeller(x),url=s.profile_url;
    if(!url)return;
    const key=url;
    if(!map.has(key))map.set(key,{name:s.name||'Продавец',url,type:s.type||'не указан',rating:s.rating,reviews:s.reviews_count,logo:s.logo,count:0,prices:[],groups:new Set()});
    const v=map.get(key);v.count++;if(Number(x.price)>0)v.prices.push(Number(x.price));
    (x.search_groups||[x.search_group]).filter(Boolean).forEach(k=>v.groups.add(k));
  });
  const sellers=[...map.values()].sort((a,b)=>b.count-a.count);
  $('sellerInfo').textContent='Профилей продавцов в текущей выборке: '+sellers.length+'. Частные продавцы могут не иметь публичной ссылки на профиль.';
  const q=($('sellerSearch').value||'').toLowerCase();
  const shown=sellers.filter(s=>(s.name+' '+[...s.groups].join(' ')).toLowerCase().includes(q)).slice(0,60);
  $('sellerList').innerHTML=shown.length?shown.map((s,i)=>{
    const avg=median(s.prices);
    return '<div class="panel"><div class="row between"><div><strong>'+(i+1)+'. '+esc(s.name)+'</strong><div class="smalltext">'+esc(s.type)+'</div></div><span class="tag">'+s.count+' объявл. в выборке</span></div><div class="kpi"><div><div class="metric-label">Рейтинг Авито</div><strong>'+(s.rating??'—')+'</strong></div><div><div class="metric-label">Отзывы</div><strong>'+(s.reviews??'—')+'</strong></div><div><div class="metric-label">Средняя цена выборки</div><strong>'+(avg?fmt(avg):'—')+'</strong></div></div><div class="smalltext">'+[...s.groups].map(esc).join(' · ')+'</div><div class="row section"><a class="btn small" target="_blank" rel="noopener" href="'+safe(s.url)+'">Профиль Авито ↗</a></div></div>';
  }).join(''):'<div class="empty">В текущих объявлениях нет продавцов с доступными публичными профилями. AMI не будет придумывать продавцов или продажи.</div>';
}
function updateStatus(){
  const t=$('dataStatus');
  if(t&&data.generated_at)t.textContent='Данные: '+new Date(data.generated_at).toLocaleDateString('ru-RU');
}
$('sellerSearch').addEventListener('input',renderSellers);
$('calcAdPrice').onclick=()=>{
  const cost=Number($('adCost').value)||0,expenses=Number($('adExpenses').value)||0,fees=Number($('adFees').value)||0,margin=Number($('adMargin').value)||0;
  const group=allListings.filter(x=>Number(x.price)>0&&(
    ($('adName').value||'').toLowerCase().split(/\s+/).filter(w=>w.length>2).some(w=>(x.title||'').toLowerCase().includes(w))
  ));
  const marketMedian=median(group.map(x=>x.price));
  const floor=Math.ceil(cost+expenses+fees+margin);
  const recommended=marketMedian?Math.max(floor,Math.round(marketMedian)):floor;
  $('adPrice').value=recommended;
  $('aiStatus').textContent=marketMedian
    ? 'Сопоставлено объявлений: '+group.length+'. Медиана выборки '+fmt(marketMedian)+'. Минимум для целевой прибыли '+fmt(floor)+'. Рекомендация не ниже себестоимости; если рынок дешевле, проверь закупочную цену.'
    : 'Похожих объявлений не найдено. Показан минимум для целевой прибыли без комиссии Авито.';
};
$('adPhotos').addEventListener('change',()=>{
  const files=[...$('adPhotos').files].slice(0,8);
  $('adPhotoPreview').innerHTML=files.map(f=>'<img alt="Собственная фотография товара" src="'+URL.createObjectURL(f)+'">').join('');
});
function localDraft(){
  const name=$('adName').value.trim(),condition=$('adCondition').value,details=$('adDetails').value.trim();
  const price=Number($('adPrice').value)||0;
  if(!name){alert('Укажи название товара.');return false;}
  $('adTitle').value=(name+' — '+condition).slice(0,50);
  $('adDescription').value='Продаю '+name+'.\n\nСостояние: '+condition+'.\n'+(details?details+'\n':'')+'\nЦена: '+fmt(price)+'.\n\nПишите в сообщениях Авито — отвечу на вопросы.';
  $('adKeywords').value=[name,condition,'купить', 'Москва'].join(', ');
  return true;
}
$('generateAd').onclick=async()=>{
  if(!$('adName').value.trim()){alert('Укажи название товара.');return;}
  if(!$('adPrice').value)$('calcAdPrice').click();
  const endpoint=(localStorage.getItem(AI_KEY)||'').replace(/\/$/,'');
  if(!endpoint){localDraft();$('aiStatus').textContent='Подготовлен локальный черновик. Чтобы использовать YandexGPT, укажи адрес AI-сервера в разделе «Настройки».';return;}
  $('aiStatus').textContent='YandexGPT готовит объявление…';
  try{
    const response=await fetch(endpoint+'/generate',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({
      name:$('adName').value,condition:$('adCondition').value,details:$('adDetails').value,
      cost:Number($('adCost').value)||0,expenses:(Number($('adExpenses').value)||0)+(Number($('adFees').value)||0),
      target_price:Number($('adPrice').value)||0,market_sample:allListings.filter(x=>Number(x.price)>0&&($('adName').value.toLowerCase().split(/\s+/).filter(w=>w.length>2).some(w=>(x.title||'').toLowerCase().includes(w)))).slice(0,20).map(x=>({title:x.title,price:x.price,condition:x.params||''}))
    })});
    const result=await response.json();
    if(!response.ok)throw new Error(result.error||('HTTP '+response.status));
    $('adTitle').value=result.title||'';
    $('adDescription').value=result.description||'';
    $('adKeywords').value=Array.isArray(result.keywords)?result.keywords.join(', '):(result.keywords||'');
    $('aiStatus').textContent='Объявление создано YandexGPT. Проверь факты, цену и характеристики перед публикацией.';
  }catch(e){localDraft();$('aiStatus').textContent='AI-сервис недоступен: '+e.message+'. Сформирован резервный локальный черновик.';}
};
$('copyAd').onclick=async()=>{
  const text='Заголовок: '+$('adTitle').value+'\n\nОписание:\n'+$('adDescription').value+'\n\nКлючевые слова: '+$('adKeywords').value;
  try{await navigator.clipboard.writeText(text);$('aiStatus').textContent='Текст объявления скопирован.';}
  catch(e){$('adDescription').focus();$('adDescription').select();document.execCommand('copy');$('aiStatus').textContent='Текст подготовлен для копирования.';}
};
$('saveAiEndpoint').onclick=()=>{
  const v=$('aiEndpoint').value.trim();
  if(v&&!/^https:\/\//i.test(v)){alert('Нужен адрес HTTPS.');return;}
  localStorage.setItem(AI_KEY,v);$('aiStatus').textContent='Адрес AI-сервера сохранён на этом устройстве.';
};
$('aiEndpoint').value=localStorage.getItem(AI_KEY)||'';
$('testAi').onclick=async()=>{
  const endpoint=(localStorage.getItem(AI_KEY)||'').replace(/\/$/,'');
  if(!endpoint){alert('Сначала укажи адрес AI-сервера.');return;}
  try{const r=await fetch(endpoint+'/health');const j=await r.json();alert(!r.ok?'Ошибка: '+(j.error||r.status):(j.configured?'Сервер доступен и настроен.':'Worker доступен, но не хватает Yandex secrets или KV namespace.'));}
  catch(e){alert('Не удалось подключиться: '+e.message);}
};
function buildEvidenceSummary(){
  const groups=new Map();
  allListings.forEach(x=>{
    const k=x.search_group||'other';
    if(!groups.has(k))groups.set(k,{name:x.search_name||k,count:0,prices:[]});
    const g=groups.get(k);g.count++;if(Number(x.price)>0)g.prices.push(Number(x.price));
  });
  const snapshots=Array.isArray(history.snapshots)?history.snapshots:[];
  const first=snapshots[0],last=snapshots[snapshots.length-1];
  return {
    collected_at:data.generated_at||null,
    location:data.location||'Москва, радиус 100 км',
    listing_sample_count:allListings.length,
    groups:[...groups.entries()].map(([key,g])=>({
      key,name:g.name,sample_count:g.count,median_price:median(g.prices),
      first_snapshot_count:(first?.searches||[]).find(x=>x.key===key)?.unique_count??null,
      latest_snapshot_count:(last?.searches||[]).find(x=>x.key===key)?.unique_count??null
    })),
    top_sellers:[...new Map(allListings.filter(x=>getSeller(x).profile_url).map(x=>{
      const s=getSeller(x);return [s.profile_url,{name:s.name||'Продавец',profile_url:s.profile_url,rating:s.rating,reviews_count:s.reviews_count}];
    })).values()].slice(0,20),
    evidence_limits:[
      'Количество объявлений не равно количеству продаж.',
      'Динамика числа объявлений отражает предложение, а не доказанный спрос.',
      'Выборка неполная и ограничена поисками API.SH.'
    ]
  };
}
$('askAi').onclick=async()=>{
  const question=$('aiQuestion').value.trim();
  const endpoint=(localStorage.getItem(AI_KEY)||'').replace(/\/$/,'');
  if(!question){alert('Напиши вопрос.');return;}
  if(!endpoint){$('aiAnswer').textContent='Сначала подключи YandexGPT Worker в разделе «Настройки».';return;}
  $('askAi').disabled=true;$('aiAnswer').textContent='AMI анализирует доступные данные…';
  try{
    const r=await fetch(endpoint+'/ask',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({question,evidence:buildEvidenceSummary()})});
    const j=await r.json();
    if(!r.ok)throw new Error(j.error||('HTTP '+r.status));
    $('aiAnswer').textContent=j.answer||'Ответ не получен.';
  }catch(e){$('aiAnswer').textContent='AI-сервис недоступен: '+e.message;}
  finally{$('askAi').disabled=false;}
};
loadExtraData();
})();
