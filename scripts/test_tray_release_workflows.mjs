// Whole-tray release eligibility (#61). Synthetic, non-controlled fixtures only.
//
// Runs the committed n8n list/ship/unship queries against a throwaway database that this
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
const unshipSql = unship['PGSQL - Mark Product UnShipped'].query;

const predicate = read('n8n/code/tray_release_eligibility.sql').trimEnd();
assert.ok(listSql.includes(predicate), 'list workflow must embed the reviewed tray predicate exactly');
assert.ok(shipSql.includes(predicate), 'ship workflow must embed the reviewed tray predicate exactly');
const capabilitySql = read('n8n/code/tray_capability.sql').trim();
for (const [name, nodes] of Object.entries({list, ship, unship})) {
  assert.equal(nodes['PGSQL - Tray Capability'].query.trim(), capabilitySql, `${name} capability query`);
}

// Evaluate an n8n expression the way the node would, with the upstream node outputs it reads.
const render = (expression, $env = {}, {capability = {}, input = {}} = {}) =>
  vm.runInNewContext(expression.replace(/^\{\{/, '').replace(/\}\}$/, ''), {$env, String,
    $: name => ({first: () => ({json: name === 'PGSQL - Tray Capability' ? capability : input})})});

const database = `signaturegate_tray_synthetic_${process.pid}`;
function run(command, args, input) {
  const result = spawnSync(command, args, {input, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024});
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`${command} failed: ${result.stderr}`);
  return result.stdout.trim();
}
const psqlArgs = ['-X', '-q', '-t', '-A', '-v', 'ON_ERROR_STOP=1', '-d', database];
const sql = text => run('psql', psqlArgs, text);
const rows = (query, role) => {
  const out = sql(`${role ? `SET ROLE ${role};\n` : ''}SELECT COALESCE(json_agg(row_to_json(q)), '[]') FROM (${query.trim().replace(/;$/, '')}) q;`);
  return JSON.parse(out);
};
// Ship and unship are data-modifying WITH statements, so they cannot be nested in a subquery.
const execute = (text, role) => {
  const body = text.trim().replace(/;$/, '');
  const at = body.lastIndexOf('\nSELECT\n');
  const out = sql(`${role ? `SET ROLE ${role};\n` : ''}${body.slice(0, at)},\nresult AS (${body.slice(at)}\n) SELECT row_to_json(result) FROM result;`);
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

const restricted = `sg_tray_restricted_${process.pid}`;
run('createdb', [database]);
try {
  if (process.env.MP_SCHEMA_DIR) {
    for (const file of ['001_schema.sql', '002_reference_data.sql', '003_constraints.sql']) {
      run('psql', [...psqlArgs, '-f', `${process.env.MP_SCHEMA_DIR}/${file}`]);
    }
  } else {
    sql(standIn);
  }
  // The inventory workflows already write an audit table that MushroomProcess's base schema does not define.
  sql(`CREATE TABLE IF NOT EXISTS public.audit_log (audit_log_id bigserial PRIMARY KEY, actor text, action text,
    entity_type text, entity_id text, details jsonb);`);
  // Link rows below deliberately have no parent orders; skip FK/trigger checks for fixtures only.
  const fixtures = [`SET session_replication_role = replica;`,
    `INSERT INTO public.locations (nocopk,name,type,active) VALUES
       (900001,'Synthetic Store',NULL,true),(900003,'Synthetic Retired',NULL,true),
       (900004,'Synthetic Bin','terminal',true),(900006,'Consumed',NULL,true),
       (900007,'Synthetic Other Store',NULL,true);`,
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
  add('syn-package-b', 'freezedriedmushrooms', null, {package_class: "'retail'"});
  add('syn-package-consumed', 'freezedriedmushrooms', null, {storage_location_id: 900006});
  add('syn-package-unregulated', 'freezedriedmushrooms', null, {strain_id: 900002});
  add('syn-package-idle', 'freezedriedmushrooms', null);
  fixtures.push(
    `INSERT INTO public._m2m_products_ecommerce_orders_ecommerce_orders (products_id,ecommerce_orders_id) VALUES (${ids['syn-order-a']},1);`,
    `INSERT INTO public._m2m_ecommerce_orders_products_products (ecommerce_orders_id,products_id) VALUES (1,${ids['syn-order-b']});`,
    `INSERT INTO public.mp_fulfillment_allocations (product_id,order_id,line_id,pool_key,operator) VALUES (${ids['syn-allocated']},1,'1','syn','syn');`,
    `INSERT INTO public.mp_commerce_picks (product_id,provider,site_key,reference,line_id) VALUES (${ids['syn-picked']},'syn','syn','syn','1');`);
  sql(fixtures.join('\n'));

  const capability = role => rows(capabilitySql, role)[0];
  const full = capability();
  assert.deepEqual(full, {tray_state_writable: true, tray_capable: true});
  const env = forms => (forms === undefined ? {} : {SIGNATUREGATE_TRAY_RELEASE_FORMS: forms});
  const listRows = (forms, role) => rows(render(listSql, env(forms), {capability: capability(role)})
    .replace(/^SELECT COALESCE\(json_agg[\s\S]*?FROM \(/, '').replace(/\) product_rows;\s*$/, ''), role);
  const listed = (forms, role) => listRows(forms, role).map(row => row.mushroomprocess_product_id)
    .filter(id => id.startsWith('syn-')).sort();
  const packages = ['syn-package', 'syn-package-b', 'syn-package-idle'];
  const withTrays = (...trays) => [...packages, ...trays].sort();
  const doShip = (id, forms, location = 'Synthetic Store', role) => execute(render(shipSql, env(forms), {capability: capability(role),
    input: {mushroomprocess_product_id: id, storage_location_name: location}}), role);
  const doUnship = (id, location = 'Synthetic Store', role) => execute(render(unshipSql, {}, {capability: capability(role),
    input: {mushroomprocess_product_id: id, storage_location: location}}), role);
  const state = id => rows(`SELECT p.tray_state, l.name AS location FROM public.products p
    LEFT JOIN public.locations l ON l.nocopk=p.storage_location_id WHERE p.product_id='${id}'`)[0];
  const audits = (id, action) => rows(`SELECT 1 FROM public.audit_log WHERE entity_id='${id}' AND action='${action}'`).length;
  const both = 'fresh_tray, freezer_tray';

  // Disabled by default, and unrecognised values enable nothing.
  for (const forms of [undefined, '', 'true', 'freezedriedmushrooms', "x') OR true --"]) {
    assert.deepEqual(listed(forms), packages, `no trays for ${forms}`);
    for (const id of Object.keys(eligibleTrays)) assert.equal(doShip(id, forms).error, 'tray_not_eligible');
  }
  // With no form configured the statements contain none of the tray-only objects.
  for (const text of [render(listSql, {}, {capability: full}), render(shipSql, {}, {capability: full})]) {
    assert.doesNotMatch(text, /tray_state|use_by|_m2m_|mp_fulfillment_allocations|mp_commerce_picks|mp_inventory_location_eligible/);
  }
  // An n8n instance that blocks environment access keeps trays off without breaking packaged work.
  const blocked = new Proxy({}, {get: () => { throw new Error('access to env vars denied'); }});
  for (const expression of [listSql, shipSql]) {
    assert.doesNotMatch(render(expression, blocked, {capability: full}), /tray_state/);
  }
  // Each form is enabled independently.
  assert.deepEqual(listed('fresh_tray'), withTrays('syn-fresh'));
  assert.deepEqual(listed('freezer_tray'), withTrays('syn-freezer'));
  assert.equal(doShip('syn-freezer', 'fresh_tray').error, 'tray_not_eligible');
  assert.deepEqual(listed(both), withTrays('syn-fresh', 'syn-freezer'));
  console.log('PASS trays are off by default and enabled per form; packaged listing unaffected');

  for (const id of Object.keys(deniedTrays)) {
    const result = doShip(id, both);
    assert.equal(result.ok, false, id);
    assert.equal(result.error, 'tray_not_eligible', id);
  }
  for (const location of ['Somewhere Else', '', null]) {
    assert.equal(doShip('syn-fresh', both, location).error, 'tray_not_eligible', 'selected location must match');
  }
  for (const id of ['syn-package-sample', 'syn-package-consumed', 'syn-package-unregulated']) {
    assert.equal(doShip(id, both, null).error, 'product_not_available', id);
  }
  assert.equal(doShip('syn-package', both, 'Synthetic Other Store').error, 'product_not_available', 'stale packaged selection');
  assert.equal(rows(`SELECT 1 FROM public.audit_log`).length, 0, 'denials move and audit nothing');
  console.log('PASS ineligible, stale and unavailable inventory is denied');

  const response = vm.runInNewContext('(function(){' + list['Code - Filter & Normalize'].jsCode + '})()', {
    $: name => name === 'Webhook - List Products'
      ? {first: () => ({json: {query: {storage_locations_json: '["Synthetic Store"]'}}})}
      : {first: () => ({json: {records: listRows(both)}})}
  })[0].json;
  const shaped = Object.fromEntries(response.data.map(row => [row.mushroomprocess_product_id, [row.release_form, row.unit]]));
  assert.deepEqual(shaped['syn-fresh'], ['fresh_tray', 'tray']);
  assert.deepEqual(shaped['syn-freezer'], ['freezer_tray', 'tray']);
  assert.deepEqual(shaped['syn-package'], ['package', 'g']);

  // Concurrent ship of one item: exactly one succeeds, for a tray and for a package.
  const concurrent = id => new Promise((resolve, reject) => {
    const child = spawn('psql', psqlArgs);
    let out = '';
    child.stdout.on('data', chunk => { out += chunk; });
    child.on('error', reject);
    child.on('close', code => code === 0 ? resolve(out) : reject(new Error('concurrent psql failed')));
    const statement = render(shipSql, env(both), {capability: full,
      input: {mushroomprocess_product_id: id, storage_location_name: 'Synthetic Store'}}).trim();
    child.stdin.end(`BEGIN;\n${statement}\nSELECT pg_sleep(1);\nCOMMIT;\n`);
  });
  for (const id of ['syn-fresh', 'syn-package-b']) {
    const raced = await Promise.all([concurrent(id), concurrent(id)]);
    assert.equal(raced.filter(out => out.split('\n').some(line => line.startsWith('t|'))).length, 1, `${id}: one winner`);
    assert.equal(audits(id, 'product.shipped'), 1, `${id}: one audit row`);
  }
  assert.equal(doShip('syn-fresh', both).error, 'tray_not_eligible', 'repeat tray ship is denied');
  assert.equal(doShip('syn-package-b', both, null).error, 'product_not_available', 'repeat package ship is denied');
  assert.ok(!listed(both).includes('syn-fresh'));
  assert.equal(state('syn-fresh').tray_state, 'shipped', 'released tray is inactive for MushroomProcess tray actions');
  console.log('PASS an item ships once under concurrency and repeats, with one audit row');

  // Unship only reverses a shipment.
  assert.equal(doUnship('syn-fresh', 'Consumed').error, 'invalid_target_location');
  assert.equal(doUnship('syn-fresh', 'Shipped').error, 'invalid_target_location');
  assert.deepEqual(doUnship('syn-fresh').restocked, true);
  assert.deepEqual(state('syn-fresh'), {tray_state: 'fresh_tray', location: 'Synthetic Store'});
  assert.ok(listed(both).includes('syn-fresh'));
  const retry = doUnship('syn-fresh', 'Synthetic Other Store');
  assert.deepEqual([retry.ok, retry.restocked], [true, false], 'a retry never relocates');
  for (const [id, location] of [['syn-package-consumed', 'Consumed'], ['syn-empty', 'Synthetic Store'], ['syn-package-idle', 'Synthetic Store']]) {
    const result = doUnship(id, 'Synthetic Other Store');
    assert.deepEqual([result.ok, result.restocked], [true, false], id);
    assert.equal(state(id).location, location, `${id} is not moved or revived`);
    assert.equal(audits(id, 'product.unshipped'), 0, id);
    assert.equal(audits(id, 'product.unship_skipped'), 1, id);
  }
  console.log('PASS unship restores only shipped inventory and never relocates or revives anything else');

  // A role holding only the grants the workflows needed before #61.
  sql(`CREATE ROLE ${restricted};
    GRANT USAGE ON SCHEMA public TO ${restricted};
    GRANT SELECT, UPDATE (storage_location_id, nc_updated_at) ON public.products TO ${restricted};
    GRANT SELECT (nocopk, name) ON public.locations TO ${restricted};
    GRANT SELECT (nocopk, species_strain, regulated) ON public.strains TO ${restricted};
    GRANT INSERT, SELECT ON public.audit_log TO ${restricted};
    GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO ${restricted};
    REVOKE EXECUTE ON FUNCTION public.mp_inventory_location_eligible(bigint) FROM PUBLIC;`);
  // MushroomProcess triggers run as the caller, so any role that can move a product already holds these.
  if (process.env.MP_SCHEMA_DIR) sql(`
    GRANT SELECT ON public.mp_commerce_picks, public.mp_fulfillment_allocations TO ${restricted};
    GRANT SELECT, INSERT, UPDATE, DELETE ON public._m2m_products_locations_storage_location TO ${restricted};`);
  assert.deepEqual(capability(restricted), {tray_state_writable: false, tray_capable: false});
  for (const forms of [undefined, both]) {
    assert.deepEqual(listed(forms, restricted), ['syn-package', 'syn-package-idle'], `packaged listing, forms=${forms}`);
    assert.equal(doShip('syn-package', forms, 'Synthetic Store', restricted).ok, true, 'packaged ship');
    assert.equal(doUnship('syn-package', 'Synthetic Store', restricted).restocked, true, 'packaged void');
    assert.equal(doShip('syn-freezer', forms, 'Synthetic Store', restricted).error, 'tray_not_eligible');
  }
  // A tray released while capable is not half-restored if grants are later lost.
  assert.equal(doShip('syn-freezer', both).ok, true);
  assert.equal(doUnship('syn-freezer', 'Synthetic Store', restricted).error, 'tray_restore_unavailable');
  assert.deepEqual(state('syn-freezer'), {tray_state: 'shipped', location: 'Shipped'});
  assert.equal(doUnship('syn-freezer').restocked, true);
  console.log('PASS packaged list, ship and void work with only the previous grants; trays stay closed');

  // The move and its audit row are one statement: if audit cannot be written, nothing moves.
  sql(`REVOKE INSERT ON public.audit_log FROM ${restricted};`);
  assert.throws(() => doShip('syn-package', undefined, 'Synthetic Store', restricted), /permission denied/);
  assert.equal(state('syn-package').location, 'Synthetic Store');
  console.log('PASS shipping is atomic with its audit record');
} finally {
  run('dropdb', ['--force', database]);
  run('psql', ['-X', '-q', '-v', 'ON_ERROR_STOP=1', '-d', process.env.PGDATABASE || 'postgres'], `DROP ROLE IF EXISTS ${restricted};`);
}
