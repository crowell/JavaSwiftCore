const s=['','_', '__','1️⃣','🔴🇸🇪','a\u0301','◌\u0301','中日韓','こんにちは、私は猫です。','吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。','ภาษาไทย','() é-2.5  OK!\n','abc\u00a0def','\ud800z\udc00','John’s dogs...','四十五','👨‍👩‍👧','a:b a:b:c','_012_','\u2163\u2460','\u05f3','\u00ad'];
for(const locale of ['en','de','ja','zh','th','he'])for(const g of ['word','sentence','grapheme']){
 let segment=new Intl.Segmenter(locale,{granularity:g});for(const str of s)print(JSON.stringify([locale,g,str,Array.from(segment.segment(str),x=>[x.index,x.segment,x.isWordLike])]))
}
