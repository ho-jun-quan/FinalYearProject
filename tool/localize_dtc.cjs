// Reviewed translations only. Missing rows intentionally retain English rather
// than guessing a safety-critical technical meaning.
const fs = require('node:fs');
const file='assets/diagnostics/dtc_reference.json';
const data=JSON.parse(fs.readFileSync(file,'utf8'));
const meanings={
 P0000:'Tiada kod kerosakan tersimpan atau bacaan alat imbasan kosong',
 P0010:'Litar penggerak kedudukan aci sesondol A (bank 1)',
 P0011:'Pemasaan kedudukan aci sesondol A terlalu awal atau prestasi sistem (bank 1)',
 P0014:'Pemasaan kedudukan aci sesondol B terlalu awal atau prestasi sistem (bank 1)',
 P0016:'Korelasi kedudukan aci engkol dengan kedudukan aci sesondol (bank 1, penderia A)',
 P0100:'Litar aliran udara jisim atau isipadu',
 P0101:'Julat atau prestasi litar aliran udara jisim atau isipadu',
 P0102:'Isyarat rendah litar aliran udara jisim atau isipadu',
 P0103:'Isyarat tinggi litar aliran udara jisim atau isipadu',
 P0115:'Litar suhu cecair penyejuk enjin',
 P0128:'Suhu cecair penyejuk di bawah suhu kawalan termostat',
 P0130:'Litar penderia oksigen (bank 1, penderia 1)',
 P0171:'Campuran udara-bahan api terlalu kurang bahan api (bank 1)',
 P0172:'Campuran udara-bahan api terlalu kaya bahan api (bank 1)',
 P0217:'Keadaan suhu enjin terlalu tinggi',
 P0300:'Salah nyala rawak atau berbilang silinder dikesan',
 P0301:'Salah nyala silinder 1 dikesan', P0302:'Salah nyala silinder 2 dikesan',
 P0303:'Salah nyala silinder 3 dikesan', P0304:'Salah nyala silinder 4 dikesan',
 P0420:'Kecekapan mangkin di bawah ambang (bank 1)',
 P0440:'Sistem kawalan pelepasan wap bahan api',
 P0455:'Kebocoran besar sistem pelepasan wap bahan api dikesan',
 P0500:'Litar penderia kelajuan kenderaan', P0524:'Tekanan minyak enjin terlalu rendah',
 P0562:'Voltan sistem rendah', P0700:'Sistem kawalan transmisi meminta lampu amaran',
 U0100:'Komunikasi dengan modul kawalan enjin terputus',
};
const systems={'Computer':'Komputer','Ignition':'Pencucuhan','Air & fuel':'Udara & bahan api','Injection':'Suntikan','Idle & speed':'Melahu & kelajuan','Emissions':'Pelepasan ekzos','Transmission':'Transmisi','Chassis & brakes':'Casis & brek','Body':'Badan kenderaan','Module network':'Rangkaian modul'};
const severity={Low:'Rendah',Medium:'Sederhana',High:'Tinggi',Critical:'Kritikal',Undetermined:'Belum ditentukan'};
const advice={Yes:'Rujukan: Ya — dalam keadaan biasa. Ini bukan jaminan keselamatan pemanduan.', Caution:'Rujukan: Berhati-hati — perjalanan singkat dengan pemanduan perlahan. Aturkan pembaikan.', No:'Berhenti serta-merta apabila selamat. Jika kenderaan tidak bergerak, elakkan memandu. Hentikan penggunaan dan baiki kenderaan.'};
for(const row of data.entries){
 const meaning=meanings[row.code];
 row.localizations={en_MY:{technicalDescription:row.technicalDescription,plainEnglishExplanation:row.plainEnglishExplanation,affectedSystem:row.affectedSystem,severity:row.severity,drivingRecommendation:row.drivingRecommendation},ms_MY:{
  ...(meaning?{technicalDescription:meaning,plainEnglishExplanation:row.code==='P0000'?'Imbasan tidak melaporkan kod kerosakan tersimpan. CarCare menganggap P0000 sebagai hasil kosong.':`ECU melaporkan: ${meaning}. Pemeriksaan diperlukan untuk menentukan puncanya; kod sahaja tidak mengenal pasti komponen yang rosak.`}:{}),
  affectedSystem:systems[row.affectedSystem],severity:severity[row.severity],drivingRecommendation:advice[row.drive],
 }};
}
fs.writeFileSync(file,JSON.stringify(data,null,2)+'\n');
console.log(Object.keys(meanings).length+' reviewed technical descriptions; '+data.entries.length+' translated safety classifications.');
