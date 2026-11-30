import fs from 'node:fs/promises';
import path from 'node:path';
import {chromium,expect} from '@playwright/test';
import {browserTarget} from '../safety.mjs';
import {connection,check} from '../database.mjs';
import {query,isolate} from '../helpers.mjs';
import {privateApp} from './private-app.mjs';
process.umask(0o077);
const target=browserTarget(),base=process.env.E2E_SETUP_DIRECTORY;
if(!base)throw Error('Private setup required');
const read=async n=>JSON.parse(await fs.readFile(path.join(base,n),'utf8'));
const app=await read('application.json');privateApp(app,target);await check();
const credentials=await read('appsmith-credentials.json'),practitioner=await read('practitioner-credentials.json');
if(!/@(?:example\.com|example\.invalid|test\.invalid)$/.test(credentials.admin)||credentials.reviewer!=='reviewer@example.com'||practitioner.username!=='practitioner@example.com')throw Error('Reserved synthetic principals required');
const person='27500000-0000-4000-8000-000000000001';
const pages=(await read('private-pages-response.json')).data.pages;
const term=pages.find(p=>p.name==='Terminology Administration');
if(!term)throw Error('Imported terminology page missing');
const termPath='/app/'+app.slug+'/'+term.slug+'-'+term.id;
const out=path.join(base,'administrative-boundaries-'+Date.now());await fs.mkdir(out,{mode:0o700});
const result={scope:'Synthetic directory manager versus reviewer/practitioner; rollback-only mutation',checks:{}};
let browser,context;
const snapshot=async()=> (await query("SELECT (SELECT md5(string_agg(row_to_json(t)::text,',' ORDER BY concept_key)) FROM organization_terminology t) terms,(SELECT count(*)::int FROM donations) donations,(SELECT count(*)::int FROM audit_log) audits"))[0];
try {
 const {db}=await connection();
 try {
  await db.query('BEGIN');await db.query('SELECT pg_advisory_xact_lock(275027)');
  await db.query("INSERT INTO people(person_id,display_name) VALUES($1,'Synthetic directory manager') ON CONFLICT(person_id) DO NOTHING",[person]);
  if((await db.query('SELECT display_name FROM people WHERE person_id=$1',[person])).rows[0]?.display_name!=='Synthetic directory manager')throw Error('Reserved administrative person differs');
  await db.query('INSERT INTO person_app_accounts(person_id,email) VALUES($1,$2) ON CONFLICT DO NOTHING',[person,credentials.admin]);
  const identities=(await db.query('SELECT person_id FROM person_app_accounts WHERE email_normalized=lower($1) AND status=\'active\'',[credentials.admin])).rows;
  if(identities.length!==1||identities[0].person_id!==person)throw Error('Reserved administrative account mapping differs');
  await db.query("INSERT INTO person_roles(person_id,role_key,assigned_by) VALUES($1,'directory_manager','test3_administrative_boundary') ON CONFLICT DO NOTHING",[person]);
  const roles=(await db.query('SELECT role_key FROM person_roles WHERE person_id=$1 ORDER BY role_key',[person])).rows;
  if(roles.length!==1||roles[0].role_key!=='directory_manager')throw Error('Directory-only role fixture differs');
  await db.query("INSERT INTO terminology_concepts(concept_key,concept_kind,description) VALUES('synthetic_admin_scope','workflow','Synthetic administrative boundary fixture') ON CONFLICT DO NOTHING");
  await db.query("INSERT INTO organization_terminology(concept_key,singular_label,plural_label,short_label,updated_by) VALUES('synthetic_admin_scope','Synthetic administration','Synthetic administrations','Synthetic','test3_administrative_boundary') ON CONFLICT DO NOTHING");
  const termFixture=(await db.query("SELECT t.description,o.updated_by FROM terminology_concepts t JOIN organization_terminology o USING(concept_key) WHERE concept_key='synthetic_admin_scope'")).rows[0];
  if(termFixture?.description!=='Synthetic administrative boundary fixture'||termFixture.updated_by!=='test3_administrative_boundary')throw Error('Reserved terminology fixture differs');
  await db.query('COMMIT');result.checks.reservedDirectoryOnlyFixture=true;
 }catch(error){await db.query('ROLLBACK');throw error;}finally{await db.end();}
 const before=await snapshot();
 const access=(await query('SELECT is_directory_manager,is_document_reviewer,is_donations_reviewer,is_practitioner,can_contributor_functions FROM application_access($1)',[credentials.admin]))[0];
 expect(access).toEqual({is_directory_manager:true,is_document_reviewer:false,is_donations_reviewer:false,is_practitioner:false,can_contributor_functions:false});result.checks.backendAdministrativeSeparation=true;
 const transaction=await connection();
 try {
  const sql="SELECT issue20_set_organization_terminology($1,$2,'Synthetic scope proof','Synthetic scope proofs','Scope',true,'Synthetic rollback proof')";
  const concept='synthetic_admin_scope';
  for(const actor of [credentials.reviewer,practitioner.username]) {
   await transaction.db.query('BEGIN');let denied=false;
   try{await transaction.db.query(sql,[actor,concept]);}catch(error){denied=error.message==='Directory manager permission required';}
   finally{await transaction.db.query('ROLLBACK');}
   if(!denied)throw Error('Non-manager terminology mutation not canonically denied');
  }
  await transaction.db.query('BEGIN');await transaction.db.query(sql,[credentials.admin,concept]);
  const audit=(await transaction.db.query('SELECT actor FROM audit_log ORDER BY created_at DESC,audit_log_id DESC LIMIT 1')).rows[0];
  if(audit.actor!==credentials.admin.toLowerCase())throw Error('Administrative rollback audit actor differs');
  await transaction.db.query('ROLLBACK');result.checks.managerMutationAllowedOthersDeniedAndRolledBack=true;
 }finally{await transaction.db.query('ROLLBACK');await transaction.db.end();}
 browser=await chromium.launch();
 const actors=[{email:credentials.admin,password:credentials.adminPassword,manager:true},{email:credentials.reviewer,password:credentials.reviewerPassword},{email:practitioner.username,password:practitioner.password}];
 for(const actor of actors) {
  context=await browser.newContext();await isolate(context);await context.tracing.start({screenshots:true,snapshots:true});
  const page=await context.newPage();await page.goto(target.origin+'/user/login');
  await page.getByPlaceholder('Enter your email',{exact:true}).fill(actor.email);await page.getByPlaceholder('Enter your password',{exact:true}).fill(actor.password);await page.getByRole('button',{name:'Sign in',exact:true}).click();await expect(page.getByPlaceholder('Enter your password',{exact:true})).toBeHidden({timeout:30000});
  await page.goto(target.origin+termPath);
  const editor=page.locator('[data-widgetname-cy="inpTermSingular"]');
  if(actor.manager){await expect(editor).toBeVisible({timeout:30000});await expect(page.locator('[data-widgetname-cy="selTerminologyConcept"]')).toBeVisible();result.checks.managerBrowserAdministration=true;
   await page.goto(target.origin+target.app);await expect(page.locator('[data-widgetname-cy="btnSubmitDonation"]')).toBeHidden({timeout:30000});result.checks.managerHasNoContributionControls=true;
  }else{await expect(page.getByText('You need Directory Manager permission to administer terminology.',{exact:true})).toBeVisible({timeout:30000});await expect(editor).toBeHidden();result.checks[actor.email===credentials.reviewer?'reviewerBrowserDenied':'practitionerBrowserDenied']=true;}
  await expect(page.locator('[data-widgetname-cy="navMenuPeople"]')).toBeVisible();
  await context.tracing.stop({path:path.join(out,'private-role-'+actors.indexOf(actor)+'-trace.zip')});await context.close();context=null;
 }
 expect(await snapshot()).toEqual(before);result.checks.terminologyDonationsAndAuditPreserved=true;result.passed=true;
}catch(error){result.passed=false;result.errorClass=error.constructor.name;await fs.writeFile(path.join(out,'private-error.txt'),String(error));if(context){const p=context.pages()[0];if(p)await fs.writeFile(path.join(out,'private-body.txt'),await p.locator('body').innerText());}}
finally{if(context){await context.tracing.stop({path:path.join(out,'private-failed-trace.zip')}).catch(()=>{});await context.close();}if(browser)await browser.close();await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));console.log(JSON.stringify({evidence:out,...result}));}
if(!result.passed)process.exitCode=1;
