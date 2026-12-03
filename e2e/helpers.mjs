import fs from 'node:fs/promises';
import crypto from 'node:crypto';
import {browserTarget} from './safety.mjs';
import {connection,check} from './database.mjs';
export async function selectors() {
  if(process.env.E2E_SELECTORS_REVIEWED!=='1')throw new Error('Review semantic locators against the real isolated Appsmith first');
  return JSON.parse(await fs.readFile(process.env.E2E_SELECTORS_FILE,'utf8'));
}
export function locate(page,descriptor) {
  let scope=page;
  if(descriptor.widget) {
    if(!/^[A-Za-z_][A-Za-z0-9_]*$/.test(descriptor.widget))throw new Error('Invalid reviewed widget identity');
    scope=page.locator('[data-widgetname-cy="'+descriptor.widget+'"]');
  }
  if(descriptor.label)return scope.getByLabel(descriptor.label,{exact:true});
  if(descriptor.placeholder)return scope.getByPlaceholder(descriptor.placeholder,{exact:true});
  if(descriptor.text)return scope.getByText(descriptor.text,{exact:true});
  if(descriptor.textPrefix) {
    const escaped=descriptor.textPrefix.replace(/[.*+?^${}()|[\]\\]/g,'\\$&');
    return scope.getByText(new RegExp('^'+escaped));
  }
  if(descriptor.role && typeof descriptor.name==='string')return scope.getByRole(descriptor.role,{name:descriptor.name,exact:true});
  if(descriptor.widget)return scope;
  throw new Error('Only reviewed widget, semantic role/name, exact text, placeholder or label locators accepted');
}
export async function isolate(context) {
  const {origin}=browserTarget();
  const libraryURL='https://cdn.jsdelivr.net/npm/jspdf@4.2.1/dist/jspdf.umd.min.js';
  const library=process.env.E2E_JSPDF_ASSET?await fs.readFile(process.env.E2E_JSPDF_ASSET):null;
  if(library && crypto.createHash('sha256').update(library).digest('hex')!=='e6551fcdc32f09d6853b2c5126d18d01d9447e0da618a41a11ebeee0f6c20d54')
    throw new Error('Pinned jsPDF acceptance asset differs');
  await context.route('**/*',route=>{
    if(library && route.request().url()===libraryURL)
      return route.fulfill({status:200,contentType:'application/javascript',headers:{'access-control-allow-origin':'*'},body:library});
    const url=new URL(route.request().url());
    return url.origin===origin ? route.continue() : route.abort('blockedbyclient');
  });
  await context.routeWebSocket('**/*',ws=>{
    const url=new URL(ws.url());
    const same=url.origin.replace(/^ws/,'http')===origin;
    if(same)ws.connectToServer();else ws.close({code:1008,reason:'External integration blocked'});
  });
}
export async function query(sql,params=[]) {
  await check();const {db}=await connection();try{return (await db.query(sql,params)).rows;}finally{await db.end();}
}
