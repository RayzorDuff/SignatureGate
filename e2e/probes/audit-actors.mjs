// Exactly two marked synthetic UI writes; never reset or replay existing notes.
import fs from 'node:fs/promises';
import path from 'node:path';
import {chromium,expect} from '@playwright/test';
import {browserTarget} from '../safety.mjs';
import {check} from '../database.mjs';
import {query,isolate,locate} from '../helpers.mjs';
import {privateApp} from './private-app.mjs';
process.umask(0o077);
const target=browserTarget(),base=process.env.E2E_SETUP_DIRECTORY;
if(!base)throw Error('Private setup directory required');
const read=async n=>JSON.parse(await fs.readFile(path.join(base,n),'utf8'));
const app=await read('application.json');privateApp(app,target);await check();
const reviewed=JSON.parse(await fs.readFile(new URL('../selectors.test3.json',import.meta.url),'utf8'));
const reviewer=await read('appsmith-credentials.json'),practitioner=await read('practitioner-credentials.json');
if(reviewer.reviewer!=='reviewer@example.com'||practitioner.username!=='practitioner@example.com'||practitioner.created!==true)
  throw Error('Fixed synthetic accounts required');
// Separate fixed notes preserve earlier named-artifact evidence and reject replay.
const exportKind=app.name==='SignatureGate PR52 Scoped E2E'?'scoped':'named';
const cases=[
 {actor:reviewer.reviewer,password:reviewer.reviewerPassword,person:'27000000-0000-4000-8000-000000000001',
  label:'Anonymous cash donor',cents:141,note:`SignatureGate PR52 ${exportKind} export reviewer audit fixture`,kind:'anonymous'},
 {actor:practitioner.username,password:practitioner.password,person:'27000000-0000-4000-8000-000000000002',
  label:'Synthetic assigned participant (Contributor and Participant)',cents:143,note:`SignatureGate PR52 ${exportKind} export practitioner audit fixture`,kind:'identified'},
];
const out=path.join(base,'audit-actors-'+Date.now());await fs.mkdir(out,{mode:0o700});
const result={scope:'Two synthetic browser cash entries and individual audit actors',checks:{}};
const counts=async()=> (await query("SELECT (SELECT count(*)::int FROM donations) donations,(SELECT count(*)::int FROM audit_log) audits,(SELECT count(*)::int FROM donations WHERE notes='SignatureGate E2E cash operation' AND amount_cents=137) original_cash"))[0];
const before=await counts();if(before.original_cash!==1)throw Error('Original accepted cash fixture missing');
let browser,context;
try {
 for(const c of cases) {
  if((await query('SELECT donation_id FROM donations WHERE notes=$1',[c.note])).length)
    throw Error('Marked write already exists: inspect receipt instead of resubmitting');
  const principal=(await query('SELECT person_id FROM application_access($1)',[c.actor]))[0];
  if(principal?.person_id!==c.person)throw Error('Synthetic actor identity differs');
 }
 browser=await chromium.launch();
 for(const c of cases) {
  context=await browser.newContext();await isolate(context);await context.tracing.start({screenshots:true,snapshots:true});
  const page=await context.newPage();await page.goto(target.origin+'/user/login');
  await locate(page,reviewed.loginEmail).fill(c.actor);await locate(page,reviewed.loginPassword).fill(c.password);
  await locate(page,reviewed.loginSubmit).click();await expect(locate(page,reviewed.loginPassword)).toBeHidden({timeout:30000});
  await page.goto(target.origin+target.app);await locate(page,reviewed.contributorSelect).click();
  await page.getByText(c.label,{exact:true}).click();await locate(page,reviewed.amount).fill((c.cents/100).toFixed(2));
  await locate(page,reviewed.notes).fill(c.note);await locate(page,reviewed.submitCash).click();
  await expect(page.getByText(c.kind==='anonymous'?'Anonymous cash donation recorded (pending review).':'Contributor cash donation recorded (pending review).',{exact:true})).toBeVisible({timeout:30000});
  await expect(locate(page,reviewed.errorFeedback)).toHaveCount(0);
  const rows=await query("SELECT d.amount_cents,d.donor_kind,d.status,a.actor,a.details->>'actor_person_id' actor_person_id FROM donations d JOIN audit_log a ON a.entity_id=d.donation_id::text AND a.action='donation.cash.created' WHERE d.notes=$1",[c.note]);
  expect(rows).toEqual([{amount_cents:c.cents,donor_kind:c.kind,status:'pending_review',actor:c.actor,actor_person_id:c.person}]);
  result.checks[c.actor==='reviewer@example.com'?'reviewerBrowserWriteAndAuditIdentity':'practitionerBrowserWriteAndAuditIdentity']=true;
  await context.tracing.stop({path:path.join(out,'private-'+c.kind+'-trace.zip')});await context.close();context=null;
 }
 const after=await counts();expect(after).toEqual({donations:before.donations+2,audits:before.audits+2,original_cash:1});
 result.checks.exactlyTwoWritesAndAuditsOriginalCashPreserved=true;result.passed=true;
} catch(error) {
 result.passed=false;result.errorClass=error.constructor.name;await fs.writeFile(path.join(out,'private-error.txt'),String(error));
 if(context){const p=context.pages()[0];if(p)await p.screenshot({path:path.join(out,'private-failure.png')});}
} finally {
 if(context){await context.tracing.stop({path:path.join(out,'private-failed-trace.zip')}).catch(()=>{});await context.close();}
 if(browser)await browser.close();await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));console.log(JSON.stringify({evidence:out,...result}));
}
if(!result.passed)process.exitCode=1;
