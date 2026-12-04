for(const locale of ['en','en-GB','pt-BR','fr','de','sv','es','ja','zh','ar','hi','ru','fi','da','ko','fa','it']){
 for(const hc of [undefined,'h11','h12','h23','h24'])for(const hour of ['numeric','2-digit'])for(const minute of [undefined,'2-digit']){
  const f=new Intl.DateTimeFormat(locale,{hour,minute,hourCycle:hc,timeZone:'UTC'});
  print(JSON.stringify([locale,hc||'',hour,minute||'',f.resolvedOptions().hour,f.format(0),f.formatToParts(0)]));
 }
}
