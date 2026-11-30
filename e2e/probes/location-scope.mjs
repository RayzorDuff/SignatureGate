// Exercise real release-page query execution; never issue/release a product.
import fs from 'node:fs/promises';
import path from 'node:path';
import {chromium,expect} from '@playwright/test';
import {browserTarget} from '../safety.mjs';
import {check} from '../database.mjs';
import {query,isolate} from '../helpers.mjs';
import {privateApp} from './private-app.mjs';
import {executedActionId} from './execution-request.mjs';
process.umask(0o077);
const target=browserTarget(),base=process.env.E2E_SETUP_DIRECTORY;
if(!base)throw Error('Private imported app setup required');
const read=async n=>JSON.parse(await fs.readFile(path.join(base,n),'utf8'));
const app=await read('application.json');privateApp(app,target);await check();
const credentials=await read('practitioner-credentials.json');
if(credentials.username!=='practitioner@example.com'||credentials.created!==true)throw Error('Synthetic practitioner required');
const release=(await read('private-pages-response.json')).data.pages.find(p=>p.name==='Sacrament Release');
const actions=(await read('private-actions-response.json')).data;
const matches=actions.filter(a=>a.pageId===release?.id&&a.name==='qAccessibleStorageLocations');
if(!release||matches.length!==1)throw Error('Expected native imported release/location query');
const action=matches[0];
const agreementActions=actions.filter(a=>a.pageId===release.id&&a.name==='qGateCheckAgreement');
if(agreementActions.length!==1)throw Error('Expected native scoped agreement query');
const out=path.join(base,'location-scope-'+Date.now());await fs.mkdir(out,{mode:0o700});
const result={scope:'Actual synthetic release page: assigned/unrelated location query; no release or provider',checks:{}};
const counts=async()=> (await query('SELECT (SELECT count(*)::int FROM releases) releases,(SELECT count(*)::int FROM member_agreements) agreements,(SELECT count(*)::int FROM donations) donations,(SELECT count(*)::int FROM audit_log) audits'))[0];
let browser,context;
try {
 const before=await counts();browser=await chromium.launch();
 for(const [kind,member,expected] of [
  ['assigned','27000000-0000-4000-8000-000000000003',[{storage_location_name:'Synthetic assigned location'}]],
  ['unrelated','27000000-0000-4000-8000-000000000004',[]],
 ]) {
  context=await browser.newContext();await isolate(context);await context.tracing.start({screenshots:true,snapshots:true});
  const page=await context.newPage();await page.goto(target.origin+'/user/login');
  await page.getByPlaceholder('Enter your email',{exact:true}).fill(credentials.username);await page.getByPlaceholder('Enter your password',{exact:true}).fill(credentials.password);await page.getByRole('button',{name:'Sign in',exact:true}).click();await expect(page.getByPlaceholder('Enter your password',{exact:true})).toBeHidden({timeout:30000});
  const responsePromise=page.waitForResponse(response=>{
   if(!response.url().includes('/actions/execute'))return false;
   return executedActionId(response.request().postData())===action.id;
  },{timeout:45000});
  const agreementPromise=page.waitForResponse(response=>response.url().includes('/actions/execute')&&executedActionId(response.request().postData())===agreementActions[0].id,{timeout:45000});
  await page.goto(target.origin+'/app/'+app.slug+'/'+release.slug+'-'+release.id+'?member_id='+member);
  const response=await responsePromise;const payload=await response.json();await fs.writeFile(path.join(out,'private-'+kind+'-query.json'),JSON.stringify(payload));
  if(response.status()!==200||payload.data?.isExecutionSuccess!==true)throw Error('Native location query execution failed; preserve private response');
  let rows=payload.data.body;if(typeof rows==='string')rows=JSON.parse(rows);
  expect(rows).toEqual(expected);result.checks[kind+'BrowserLocationScope']=true;
  const agreementResponse=await agreementPromise;const agreementPayload=await agreementResponse.json();await fs.writeFile(path.join(out,'private-'+kind+'-agreement.json'),JSON.stringify(agreementPayload));
  if(agreementResponse.status()!==200||agreementPayload.data?.isExecutionSuccess!==true)throw Error('Native agreement query execution failed');
  let agreements=agreementPayload.data.body;if(typeof agreements==='string')agreements=JSON.parse(agreements);
  if(kind==='assigned')expect(agreements.map(a=>a.member_agreement_id)).toEqual(['27600000-0000-4000-8000-000000000013']);else expect(agreements).toEqual([]);
  result.checks[kind+'BrowserAgreementScope']=true;
  await expect(page.locator('[data-widgetname-cy="navMenuPeople"]')).toBeVisible();
  await context.tracing.stop({path:path.join(out,'private-'+kind+'-trace.zip')});await context.close();context=null;
 }
 expect(await counts()).toEqual(before);result.checks.noReleaseDonationOrAuditMutation=true;result.passed=true;
}catch(error){result.passed=false;result.errorClass=error.constructor.name;await fs.writeFile(path.join(out,'private-error.txt'),String(error));if(context){const p=context.pages()[0];if(p)await fs.writeFile(path.join(out,'private-body.txt'),await p.locator('body').innerText());}}
finally{if(context){await context.tracing.stop({path:path.join(out,'private-failed-trace.zip')}).catch(()=>{});await context.close();}if(browser)await browser.close();await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));console.log(JSON.stringify({evidence:out,...result}));}
if(!result.passed)process.exitCode=1;
