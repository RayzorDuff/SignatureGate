// Whole-tray release eligibility (#61). Synthetic, non-controlled fixtures only.
//
// Runs the committed n8n list/ship queries against a throwaway database that this
// script creates and drops. Needs psql/createdb/dropdb and the usual PG* variables
// pointing at a disposable server. Set MP_SCHEMA_DIR to a MushroomProcess
// schema/pgsql/base directory to run against the real inventory schema instead of
// the minimal stand-in below.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';

const read = path => fs.readFileSync(new URL('../' + path, import.meta.url), 'utf8');
const workflow = name => Object.fromEntries(JSON.parse(read(`n8n/workflows/SignatureGate - PGSQL - ${name}.json`))
  .nodes.map(node => [node.name, node.parameters]));
const list = workflow('List Available Sacrament Products');
const ship = workflow('Mark Product Shipped');
const unship = workflow('Mark Product UnShipped');
const listSql = list['PGSQL - List Available Products'].query;
const shipSql = ship['PGSQL - Mark Product Shipped'].query;

const predicate = read('n8n/code/tray_release_eligibility.sql').trimEnd();
assert.ok(listSql.includes(predicate), 'list workflow must embed the reviewed tray predicate exactly');
assert.ok(shipSql.includes(predicate), 'ship workflow must embed the reviewed tray predicate exactly');

const render = (expression, $env = {}, $json = {}) =>
  vm.runInNewContext(expression.replace(/^\{\{/, '').replace(/\}\}$/, ''), {$env, $json, String});

const database = `signaturegate_tray_synthetic_${process.pid}`;
function run(command, args, input) {
  const result = spawnSync(command, args, {input, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024});
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`${command} failed: ${result.stderr}`);
  return result.stdout.trim();
}
const psqlArgs = ['-X', '-q', '-t', '-A', '-v', 'ON_ERROR_STOP=1', '-d', database];
const sql = text => run('psql', psqlArgs, text);
const rows = query => {
  const out = sql(`SELECT COALESCE(json_agg(row_to_json(q)), '[]') FROM (${query.trim().replace(/;$/, '')}) q;`);
  return JSON.parse(out);
};
// The ship statement is a data-modifying WITH, so it cannot be nested in a subquery.
const shipQuery = text => {
  const out = sql(text.trim().replace(/;$/, '').replace(/\nSELECT\n  \(upd\.nocopk/, ',\nresult AS (\nSELECT\n  (upd.nocopk') +
    '\n) SELECT row_to_json(result) FROM result;');
  return JSON.parse(out);
};

const standIn = `
CREATE TABLE public.locations (nocopk bigint PRIMARY KEY, name text, type text, active boolean);
CREATE TABLE public.strains (nocopk bigint PRIMARY KEY, species_strain text, regulated boolean);
CREATE TABLE public.products (nocopk bigint PRIMARY KEY, product_id text UNIQUE, airtable_id text, name_mat text,
  item_category_mat text, tray_state text, net_weight_g numeric, use_by date, package_class text,
  storage_location_id bigint, strain_id bigint, nc_updated_at timestamptz);
CREATE TABLE public._m2m_products_ecommerce_orders_ecommerce_orders (products_id bigint, ecommerce_orders_id bigint);
CREATE TABLE public._m2m_ecommerce_orders_products_products (ecommerce_orders_id bigint, products_id bigint);
CREATE TABLE public.mp_fulfillment_allocations (product_id bigint, order_id bigint, line_id text, pool_key text, operator text);
CREATE TABLE public.mp_commerce_picks (product_id bigint, provider text, site_key text, reference text, line_id text);
CREATE FUNCTION public.mp_inventory_location_eligible(p_id bigint) RETURNS boolean LANGUAGE sql STABLE AS $f$
 SELECT coalesce((SELECT active IS DISTINCT FROM false
 AND coalesce(name,'')<>'' AND lower(coalesce(type,'')) NOT IN ('terminal','exception')
 AND regexp_replace(lower(name),'[^a-z0-9]','','g') !~
 '(shipped|expired|consumed|compost|retired|missing|contaminated|inviable|invalid|quarantine)'
 FROM public.locations WHERE nocopk=p_id),false);
$f$;`;

// id: [category, tray_state, overrides]
const eligibleTrays = {
  'syn-fresh': ['fresh_tray', 'fresh_tray'],
  'syn-freezer': ['freezer_tray', 'freezer_tray']
};
const deniedTrays = {
  'syn-freeze-drying': ['freezer_tray', 'freeze_drying'],
  'syn-empty': ['freezer_tray', 'empty_tray'],
  'syn-spoiled': ['fresh_tray', 'spoiled'],
  'syn-mismatch': ['fresh_tray', 'freezer_tray'],
  'syn-no-state': ['fresh_tray', null],
  'syn-sample': ['fresh_tray', 'fresh_tray', {package_class: "' Sample '"}],
  'syn-outdated': ['fresh_tray', 'fresh_tray', {use_by: 'CURRENT_DATE - 1'}],
  'syn-unregulated': ['fresh_tray', 'fresh_tray', {strain_id: 900002}],
  'syn-no-strain': ['fresh_tray', 'fresh_tray', {strain_id: 'NULL'}],
  'syn-retired-location': ['freezer_tray', 'freezer_tray', {storage_location_id: 900003}],
  'syn-terminal-type': ['freezer_tray', 'freezer_tray', {storage_location_id: 900004}],
  'syn-no-location': ['freezer_tray', 'freezer_tray', {storage_location_id: 'NULL'}],
  'syn-order-a': ['fresh_tray', 'fresh_tray'],
  'syn-order-b': ['fresh_tray', 'fresh_tray'],
  'syn-allocated': ['fresh_tray', 'fresh_tray'],
  'syn-picked': ['fresh_tray', 'fresh_tray']
};

run('createdb', [database]);
try {
  if (process.env.MP_SCHEMA_DIR) {
    for (const file of ['001_schema.sql', '002_reference_data.sql', '003_constraints.sql']) {
      run('psql', [...psqlArgs, '-f', `${process.env.MP_SCHEMA_DIR}/${file}`]);
    }
  } else {
    sql(standIn);
  }
  // Link rows below deliberately have no parent orders; skip FK/trigger checks for fixtures only.
  const fixtures = [`SET session_replication_role = replica;`,
    `INSERT INTO public.locations (nocopk,name,type,active) VALUES
       (900001,'Synthetic Store',NULL,true),(900003,'Synthetic Retired',NULL,true),
       (900004,'Synthetic Bin','terminal',true);`,
    `INSERT INTO public.locations (nocopk,name,active) SELECT 900005,'Shipped',true
       WHERE NOT EXISTS (SELECT 1 FROM public.locations WHERE lower(name)='shipped');`,
    `INSERT INTO public.strains (nocopk,species_strain,regulated) VALUES
       (900001,'Synthetic regulated fixture',true),(900002,'Synthetic unregulated fixture',false);`];
  let next = 900000;
  const ids = {};
  const add = (id, category, state, extra = {}) => {
    const row = {nocopk: ++next, product_id: `'${id}'`, name_mat: `'${id}'`, item_category_mat: `'${category}'`,
      tray_state: state === null ? 'NULL' : `'${state}'`, net_weight_g: 453.59, strain_id: 900001,
      storage_location_id: 900001, ...extra};
    ids[id] = next;
    fixtures.push(`INSERT INTO public.products (${Object.keys(row)}) VALUES (${Object.values(row)});`);
  };
  for (const [id, args] of Object.entries({...eligibleTrays, ...deniedTrays})) add(id, ...args);
  add('syn-package', 'freezedriedmushrooms', null, {package_class: "'retail'", net_weight_g: 28});
  add('syn-package-sample', 'freezedriedmushrooms', null, {package_class: "'sample'"});
  fixtures.push(
    `INSERT INTO public._m2m_products_ecommerce_orders_ecommerce_orders (products_id,ecommerce_orders_id) VALUES (${ids['syn-order-a']},1);`,
    `INSERT INTO public._m2m_ecommerce_orders_products_products (ecommerce_orders_id,products_id) VALUES (1,${ids['syn-order-b']});`,
    `INSERT INTO public.mp_fulfillment_allocations (product_id,order_id,line_id,pool_key,operator) VALUES (${ids['syn-allocated']},1,'1','syn','syn');`,
    `INSERT INTO public.mp_commerce_picks (product_id,provider,site_key,reference,line_id) VALUES (${ids['syn-picked']},'syn','syn','syn','1');`);
  sql(fixtures.join('\n'));

  const listed = env => rows(render(listSql, env).replace(/^SELECT COALESCE\(json_agg[\s\S]*?FROM \(/, '').replace(/\) product_rows;\s*$/, ''))
    .filter(row => row.mushroomprocess_product_id.startsWith('syn-'))
    .map(row => row.mushroomprocess_product_id).sort();
  const env = forms => (forms === undefined ? {} : {SIGNATUREGATE_TRAY_RELEASE_FORMS: forms});
  const body = (id, location = 'Synthetic Store') => ({mushroomprocess_product_id: id, storage_location_name: location});
  const doShip = (id, forms, location) => shipQuery(render(shipSql, env(forms), body(id, location)));
  const both = 'fresh_tray, freezer_tray';

  // Disabled by default, and unrecognised values enable nothing.
  for (const forms of [undefined, '', 'true', 'freezedriedmushrooms', "x') OR true --"]) {
    assert.deepEqual(listed(env(forms)), ['syn-package'], `no trays for ${forms}`);
    for (const id of Object.keys(eligibleTrays)) assert.equal(doShip(id, forms).error, 'tray_not_eligible');
  }
  // Each form is enabled independently.
  assert.deepEqual(listed(env('fresh_tray')), ['syn-fresh', 'syn-package']);
  assert.deepEqual(listed(env('freezer_tray')), ['syn-freezer', 'syn-package']);
  assert.equal(doShip('syn-freezer', 'fresh_tray').error, 'tray_not_eligible');
  assert.deepEqual(listed(env(both)), ['syn-freezer', 'syn-fresh', 'syn-package']);
  console.log('PASS trays are off by default and enabled per form; packaged listing unaffected');

  for (const id of Object.keys(deniedTrays)) {
    const result = doShip(id, both);
    assert.equal(result.ok, false, id);
    assert.equal(result.error, 'tray_not_eligible', id);
  }
  for (const location of ['Somewhere Else', '', null]) {
    assert.equal(doShip('syn-fresh', both, location).error, 'tray_not_eligible', 'selected location must match');
  }
  assert.equal(rows(`SELECT 1 FROM public.products p JOIN public.locations l ON l.nocopk=p.storage_location_id
    WHERE p.product_id LIKE 'syn-%' AND lower(l.name)='shipped'`).length, 0, 'denials move nothing');
  console.log('PASS ineligible lifecycle, sample, strain, location, order and stale-selection trays are denied');

  const response = vm.runInNewContext('(function(){' + list['Code - Filter & Normalize'].jsCode + '})()', {
    $: name => name === 'Webhook - List Products'
      ? {first: () => ({json: {query: {storage_locations_json: '["Synthetic Store"]'}}})}
      : {first: () => ({json: {records: rows(render(listSql, env(both)).replace(/^SELECT COALESCE\(json_agg[\s\S]*?FROM \(/, '').replace(/\) product_rows;\s*$/, ''))}})}
  })[0].json;
  const shaped = Object.fromEntries(response.data.map(row => [row.mushroomprocess_product_id, [row.release_form, row.unit]]));
  assert.deepEqual(shaped['syn-fresh'], ['fresh_tray', 'tray']);
  assert.deepEqual(shaped['syn-freezer'], ['freezer_tray', 'tray']);
  assert.deepEqual(shaped['syn-package'], ['package', 'g']);

  // Concurrent ship of one tray: exactly one succeeds.
  const concurrent = () => new Promise((resolve, reject) => {
    const child = spawn('psql', psqlArgs);
    let out = '';
    child.stdout.on('data', chunk => { out += chunk; });
    child.on('error', reject);
    child.on('close', code => code === 0 ? resolve(out) : reject(new Error('concurrent psql failed')));
    child.stdin.end(`BEGIN;\n${render(shipSql, env(both), body('syn-fresh')).trim()}\nSELECT pg_sleep(1);\nCOMMIT;\n`);
  });
  const raced = await Promise.all([concurrent(), concurrent()]);
  assert.equal(raced.filter(out => out.split('\n').some(line => line.startsWith('t|'))).length, 1, 'one winner');
  assert.equal(doShip('syn-fresh', both).error, 'tray_not_eligible', 'repeat is denied');
  assert.ok(!listed(env(both)).includes('syn-fresh'));
  const trayState = id => rows(`SELECT tray_state FROM public.products WHERE product_id='${id}'`)[0].tray_state;
  assert.equal(trayState('syn-fresh'), 'shipped', 'released tray is inactive for MushroomProcess tray actions');
  console.log('PASS a tray ships once under concurrency and repeats');

  // The existing void path restores the location and the tray lifecycle state.
  sql(render(unship['PGSQL - Mark Product UnShipped'].query, {}, {mushroomprocess_product_id: 'syn-fresh', storage_location: 'Synthetic Store'}));
  assert.equal(trayState('syn-fresh'), 'fresh_tray');
  assert.ok(listed(env(both)).includes('syn-fresh'));
  // Unship never revives a tray that MushroomProcess moved to another terminal state.
  sql(render(unship['PGSQL - Mark Product UnShipped'].query, {}, {mushroomprocess_product_id: 'syn-empty', storage_location: 'Synthetic Store'}));
  assert.equal(trayState('syn-empty'), 'empty_tray');

  // Packaged behaviour is unchanged, with or without trays enabled and without a location in the request.
  assert.equal(doShip('syn-package', undefined, null).ok, true);
  assert.equal(trayState('syn-package'), null);
  console.log('PASS unship restores a tray; packaged shipping keeps its previous contract');
} finally {
  run('dropdb', ['--force', database]);
}
