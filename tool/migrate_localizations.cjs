const fs = require('node:fs');
const path = require('node:path');
function files(dir) {return fs.readdirSync(dir,{withFileTypes:true}).flatMap(e => e.isDirectory()?files(path.join(dir,e.name)):[path.join(dir,e.name)]);}
const missing = new Set();
const known = new Set(fs.readFileSync('tool/localization_ms.tsv','utf8').split(/\r?\n/).map(x=>x.split('\t')[0]));
for (const file of files('lib').filter(f=>f.endsWith('.dart')&&!f.includes('l10n'))) {
  let s=fs.readFileSync(file,'utf8'); const before=s;
  // Only text literals are app-owned. Arbitrary variable Text nodes stay intact.
  s=s.replace(/\bText\(\s*('(?:[^'\\$]|\\.)*'|"(?:[^"\\$]|\\.)*")/g,(all,lit)=>{
    const value=lit.slice(1,-1).replace(/\\'/g,"'").replace(/\\n/g,'\n');
    if (!known.has(value)) {if(/[A-Za-z]{3}/.test(value))missing.add(value); return all;}
    return all.replace('Text(', 'LocalizedText(');
  });
  s=s.replace(/(labelText:|hintText:|tooltip:|semanticLabel:)\s*('(?:[^'\\$]|\\.)*')/g,(all,property,lit)=>{
    if(!known.has(lit.slice(1,-1)))return all;
    return `${property} CarCareLocale.text(${lit})`;
  });
  if(s!==before) {
    s=s.replace(/const InputDecoration\(/g,'InputDecoration(');
    // Register parent controls with Flutter's locale so their labels/tooltips
    // update in-place without replacing a route or a text controller.
    s=s.replace(/Widget build\(BuildContext context\) \{(?!\s*Localizations.localeOf)/g,'Widget build(BuildContext context) {\n    Localizations.localeOf(context);');
  }
  if (s!==before) {
    if(!s.includes("import 'package:carcare_mobileapp/l10n/locale_controller.dart';"))s="import 'package:carcare_mobileapp/l10n/locale_controller.dart';\n"+s;
    fs.writeFileSync(file,s);
  }
}
fs.writeFileSync('tmp/unlocalized_ui.txt',[...missing].sort().join('\n'));
console.log(missing.size+' remaining literal Text messages');
