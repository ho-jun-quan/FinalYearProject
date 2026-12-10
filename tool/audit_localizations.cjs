// node tool/audit_localizations.cjs [--strict]
// Reports real migration gaps; ARB parity alone is not app-wide completeness.
const fs=require('node:fs');
const path=require('node:path');
function files(dir){return fs.readdirSync(dir,{withFileTypes:true}).flatMap(e=>e.isDirectory()?files(path.join(dir,e.name)):[path.join(dir,e.name)]);}
const en=JSON.parse(fs.readFileSync('lib/l10n/app_en_MY.arb','utf8'));
const ms=JSON.parse(fs.readFileSync('lib/l10n/app_ms_MY.arb','utf8'));
const known=new Set(Object.entries(en).filter(([k])=>!k.startsWith('@')).map(([,v])=>v));
const preserve=new Set(['CarCare','English','Bahasa Melayu','SC02-M04 • Classic SPP','CarCare • OBD debug','Proton Campro EMS700','Toyota Corolla (2005)','Toyota ISO 14230-4 KWP (5 baud init, 10.4 kbaud)','Proton EMS700 ECU',String.raw`\u00a9 OpenStreetMap contributors`]);
const missing=[];
for(const file of files('lib').filter(f=>f.endsWith('.dart')&&!f.includes(`${path.sep}l10n${path.sep}`))){
 const source=fs.readFileSync(file,'utf8');
 for(const match of source.matchAll(/(?:Text\(|LocalizedText\(|MessageCard\(|SectionTitle\(|labelText:|hintText:|tooltip:|label:)\s*((?:'[^'\r\n$]+'\s*)+)/g)){
  const message=[...match[1].matchAll(/'([^']+)'/g)].map(m=>m[1]).join('');
  if(!known.has(message)&&!preserve.has(message))missing.push({file,line:source.slice(0,match.index).split('\n').length,message});
 }
}
const rows=JSON.parse(fs.readFileSync('assets/diagnostics/dtc_reference.json','utf8')).entries;
const missingDtc=rows.filter(r=>!r.localizations?.ms_MY?.technicalDescription||!r.localizations?.ms_MY?.plainEnglishExplanation).map(r=>r.code);
const keys=Object.keys(en).filter(k=>!k.startsWith('@'));
const resourceGaps=keys.filter(k=>!ms[k]);
const report={messages:keys.length,resourceGaps,unmigratedStaticMessages:missing,
 dtcEntries:rows.length,reviewedBilingualDtcDescriptions:rows.length-missingDtc.length,
 missingDtcDescriptions:missingDtc,
 additionalManualAuditRequired:['Interpolated UI messages, dynamic model output and chat replies','Native Android/iOS layouts and background notifications on devices','Push integration (not implemented by the app)','Cloud preference sync (not supported by current server contract)']};
process.stdout.write(JSON.stringify(report,null,2)+'\n');
if(process.argv.includes('--strict')&&(resourceGaps.length||missing.length||missingDtc.length))process.exitCode=1;
