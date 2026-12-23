import {build} from 'esbuild'
import {execFileSync} from 'node:child_process'
import {readFileSync,writeFileSync,mkdirSync,mkdtempSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join} from 'node:path'
const out = '../Resources/GlassSettings'
mkdirSync(out,{recursive:true})
const temp = mkdtempSync(join(tmpdir(),'islandkit-glass-'))
try {
  execFileSync(process.execPath,['node_modules/@tailwindcss/cli/dist/index.mjs','-i','src/style.css','-o',join(temp,'style.css'),'--minify'],{stdio:'inherit'})
  const js = await build({entryPoints:['src/settings.tsx'],bundle:true,jsx:'automatic',target:'safari16',format:'iife',minify:true,write:false,legalComments:'eof',define:{'process.env.NODE_ENV':'"production"'}})
  writeFileSync(out+'/settings.js',js.outputFiles[0].contents)
  writeFileSync(out+'/styles.css',readFileSync(join(temp,'style.css')))
  
} finally {
  rmSync(temp,{recursive:true,force:true})
}

const licenses = ['react','react-dom','scheduler','@ui-sdk/core','@ui-sdk/react','tailwindcss']
const notices = ['Liquid Glass UI\n'+readFileSync('src/components/liquid-glass/LICENSE','utf8')]
for(const name of licenses) {
  const pkg=JSON.parse(readFileSync('node_modules/'+name+'/package.json','utf8'))
  notices.push(name+' '+pkg.version+'\n'+readFileSync('node_modules/'+name+'/LICENSE','utf8'))
}
writeFileSync(out+'/ThirdPartyNotices.txt',notices.join('\n\n'))
