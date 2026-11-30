// Deliberately fail one READ-ONLY synthetic browser assertion to verify reporters.
// This is an explicitly invoked harness acceptance probe, never a product/CI test.
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import {browserTarget} from '../safety.mjs';
import {check} from '../database.mjs';
import {query} from '../helpers.mjs';
import {privateApp} from './private-app.mjs';
process.umask(0o077);
const target=browserTarget(),base=process.env.E2E_SETUP_DIRECTORY;
if(!base)throw Error('Private synthetic setup required');
const app=JSON.parse(await fs.readFile(path.join(base,'application.json'),'utf8'));
privateApp(app,target);await check();
const counts=async()=> (await query('SELECT (SELECT count(*)::int FROM donations) donations,(SELECT count(*)::int FROM audit_log) audits'))[0];
const before=await counts();
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
// Keep generated test source beneath the package so module resolution is ordinary.
await fs.mkdir(path.join(root,'artifacts'),{recursive:true,mode:0o700});
const source=await fs.mkdtemp(path.join(root,'artifacts/failure-probe-source-'));
const out=path.join(base,'failure-artifacts-'+Date.now());await fs.mkdir(out,{mode:0o700});
const config=path.join(source,'playwright.config.mjs');
await fs.writeFile(config,'export default '+JSON.stringify({
 testDir:source,testMatch:'capture.spec.mjs',workers:1,retries:0,
 outputDir:path.join(out,'results'),
 reporter:[['html',{outputFolder:path.join(out,'report'),open:'never'}],['json',{outputFile:path.join(out,'results.json')}]],
 use:{headless:true,screenshot:'only-on-failure',trace:'retain-on-failure',video:'off'},
}));
await fs.writeFile(path.join(source,'capture.spec.mjs'),`
import fs from 'node:fs/promises';
import path from 'node:path';
import {test,expect} from '@playwright/test';
import {isolate} from ${JSON.stringify(path.join(root,'helpers.mjs'))};
test('Intentional synthetic read-only reporter acceptance failure',async({page,context})=>{
 await isolate(context);
 const c=JSON.parse(await fs.readFile(path.join(process.env.E2E_SETUP_DIRECTORY,'appsmith-credentials.json'),'utf8'));
 if(c.reviewer!=='reviewer@example.com')throw Error('Synthetic reviewer required');
 await page.goto(${JSON.stringify(target.origin+'/user/login')});
 await page.getByPlaceholder('Enter your email',{exact:true}).fill(c.reviewer);
 await page.getByPlaceholder('Enter your password',{exact:true}).fill(c.reviewerPassword);
 await page.getByRole('button',{name:'Sign in',exact:true}).click();
 await expect(page.getByPlaceholder('Enter your password',{exact:true})).toBeHidden({timeout:30000});
 await page.goto(${JSON.stringify(target.origin+target.app)});
 await expect(page.locator('[data-widgetname-cy="navMenuPeople"]')).toBeVisible();
 expect('intentional synthetic reporter failure').toBe('artifact acceptance sentinel');
});
`);
const run=spawnSync(process.execPath,[path.join(root,'node_modules/@playwright/test/cli.js'),'test','--config',config],{cwd:root,env:process.env,encoding:'utf8'});
await fs.writeFile(path.join(out,'private-runner.log'),(run.stdout||'')+(run.stderr||''));
const report=JSON.parse(await fs.readFile(path.join(out,'results.json'),'utf8'));
// Reporters can copy assets with explicit modes despite the inherited umask.
// The outer directory is already private; make every nested artifact owner-only.
const walk=async dir=>{await fs.chmod(dir,0o700);let files=[];for(const e of await fs.readdir(dir,{withFileTypes:true})){const p=path.join(dir,e.name);if(e.isDirectory())files.push(...await walk(p));else{await fs.chmod(p,0o600);files.push(p);}}return files;};
const files=await walk(out),after=await counts();
const checks={
 intentionalFailureRecorded:run.status===1&&report.stats.unexpected===1&&report.stats.flaky===0,
 intendedAssertionReached:JSON.stringify(report).includes('artifact acceptance sentinel'),
 screenshot:files.some(p=>p.endsWith('.png')),trace:files.some(p=>p.endsWith('trace.zip')),
 htmlReport:files.includes(path.join(out,'report/index.html')),
 unchangedDonationsAndAudits:JSON.stringify(before)===JSON.stringify(after),
 ownerOnlyFiles:(await Promise.all(files.map(async p=>(await fs.stat(p)).mode&0o077))).every(n=>n===0),
};
const result={scope:'Intentional read-only failure verifies private screenshot/trace/HTML/JSON capture; not a product failure',checks,passed:Object.values(checks).every(Boolean)};
await fs.writeFile(path.join(out,'result.json'),JSON.stringify(result,null,2));
console.log(JSON.stringify({evidence:out,...result}));if(!result.passed)process.exitCode=1;
