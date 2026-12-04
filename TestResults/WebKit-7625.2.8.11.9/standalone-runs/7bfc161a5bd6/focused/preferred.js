function check(languages) {
  let previous=new Intl.NumberFormat(), result;
  try { result = $vm.setUserPreferredLanguages(languages) } catch (e) { result=String(e) }
  print(JSON.stringify([result,previous.resolvedOptions().locale,new Intl.NumberFormat().resolvedOptions().locale,new Intl.Collator().resolvedOptions().locale,new Intl.DateTimeFormat().resolvedOptions().locale,"I".toLocaleLowerCase(),new Intl.NumberFormat("de").resolvedOptions().locale]));
}
check(["fr-FR"]); check(["bad tag","tr"]); check(["invalid!"]); check(["zh-Hant-TW"]); check([]); check({}); check(new Proxy(["de"],{}));
let events=[];check([{toString(){events.push(0);return "tr"}},{toString(){events.push(1);throw "stop"}}]);print(events.join(","));
