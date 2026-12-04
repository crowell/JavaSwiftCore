for(const locale of ['en','fr','ar','ja','he'])for(const currency of ['JPY','USD','EUR'])for(const n of [-4.2,-1,-0.001,-0,0,1,4.2])for(const signDisplay of ['auto','always','exceptZero','negative','never']){
 const f=new Intl.NumberFormat(locale,{style:'currency',currency,currencyDisplay:'name',signDisplay});
 print(JSON.stringify([locale,currency,String(1/n),signDisplay,f.format(n),f.formatToParts(n)]))
}
