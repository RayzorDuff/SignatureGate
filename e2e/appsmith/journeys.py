"""SignatureGate journeys for the MushroomProcess Appsmith harness (#58). Synthetic, non-controlled data only.

Loaded with E2E_EXTRA. The runner provides App, DB and TIMEOUT. Every journey that claims an effect, or the
absence of one, reads the database; a message alone never passes.
"""
import re
from pathlib import Path

from playwright.sync_api import expect

REPLACE_JOURNEYS = True
JSPDF_URL = 'https://cdn.jsdelivr.net/npm/jspdf@4.2.1/dist/jspdf.umd.min.js'
REVIEWER = 'reviewer@example.com'
ASSIGNED = '27000000-0000-4000-8000-000000000003'
UNRELATED = '27000000-0000-4000-8000-000000000004'
CASH_NOTE = 'SignatureGate E2E cash operation'
WIDGETS = ('txtNavigationPage', 'txtAccessDenied', 'selDonationMember', 'inpDonationAmount', 'tblAuditLog',
           'selMember', 'btnIssueRelease')


def setup(ctx):
    """Serve the one library the export loads from a CDN from a checksum-verified local copy."""
    library = (Path(__file__).parent / 'jspdf.umd.min.js').read_bytes()
    ctx.prepare_context = lambda context: context.route(JSPDF_URL, lambda route: route.fulfill(
        status=200, content_type='application/javascript', headers={'access-control-allow-origin': '*'}, body=library))
    App.visible_text = lambda app: {name: (app.w(name).first.inner_text()[:600] if app.w(name).count() else None)
                                    for name in WIDGETS}


def visit(app, page):
    app.page.goto(f'{app.origin}/applications/{app.state["application"]}/pages/{app.state["pages"][page]}')
    header = app.w('txtNavigationPage')
    for attempt in (1, 2, 3):
        expect(header).to_contain_text('Current page:', timeout=120_000)
        app.settle()
        if 'Access lookup did not complete' not in header.inner_text():
            return
        # The application's access read sometimes does not finish; it refuses the page and asks for a retry.
        # Nothing usable may be offered meanwhile, and every occurrence stays visible in the run log.
        print(f'NOTE access lookup did not complete: journey={app.journey} page={page} attempt={attempt}', flush=True)
        expect(app.w('btnIssueRelease')).to_have_count(0)
        app.shot(f'access-lookup-{attempt}')
        if attempt < 3:
            app.page.reload()
    raise AssertionError(f'{page}: access lookup did not complete after three loads')


def writes(db):
    """Counts that a denied user must not change."""
    return db.all('SELECT (SELECT count(*) FROM public.donations), (SELECT count(*) FROM public.releases), '
                  "(SELECT count(*) FROM public.audit_log WHERE action<>'auth.denied')")[0]


def authorization(ctx):
    """Anonymous and uninvited users cannot open the application; an invited viewer cannot edit it."""
    for role in ('anonymous', 'outsider'):
        app = ctx.app(None if role == 'anonymous' else role)
        app.page.goto(f'{app.origin}/applications/{app.state["application"]}/pages/{app.state["pages"]["Directory"]}')
        if role == 'anonymous':
            expect(app.page).to_have_url(re.compile('/user/login'), timeout=TIMEOUT)
        else:
            app.page.wait_for_timeout(15_000)  # give a permitted page time to render
        app.shot(role)
        assert app.w('txtNavigationPage').count() == 0, f'{role} saw the application'
        status = app.page.request.get(f'{app.origin}/api/v1/pages?applicationId={app.state["application"]}&mode=PUBLISHED')
        assert status.status in (401, 403, 404), f'{role} read the application pages: {status.status}'
    app = ctx.app('operator')
    visit(app, 'Directory')
    response = app.page.request.get(f'{app.origin}/api/v1/pages?applicationId={app.state["application"]}&mode=EDIT')
    assert response.status in (401, 403, 404) or '"pages":[]' in response.text(), f'edit mode: {response.status}'


def navigation(ctx):
    """A reviewer signs in and reaches the cash, audit and directory pages with their controls rendered."""
    app = ctx.app('reviewer')
    visit(app, 'Contributor Functions')
    expect(app.w('btnSubmitDonation')).to_be_visible(timeout=TIMEOUT)
    expect(app.w('txtAccessDenied')).to_have_count(0)
    app.shot('cash')
    app.click('btnBackToDirectory')
    expect(app.w('txtNavigationPage')).to_contain_text('Directory', timeout=TIMEOUT)
    app.shot('directory')
    visit(app, 'Audit Log')
    expect(app.w('tblAuditLog')).to_be_visible(timeout=TIMEOUT)
    app.shot('audit')
    assert not app.errors, f'page errors: {app.errors[-3:]}'


def role_denial(ctx):
    """Real pages refuse users without the role, and the database confirms nothing was written."""
    db = ctx.db
    before = writes(db)
    app = ctx.app('operator')  # may open the application, has no SignatureGate account link or role
    for page, control in (('Contributor Functions', 'btnSubmitDonation'), ('Audit Log', 'tblAuditLog'),
                          ('Sacrament Release', 'btnIssueRelease')):
        visit(app, page)
        # An unlinked account is named as such in the page header instead of the role notice.
        expect(app.w('txtNavigationPage')).to_contain_text('no active directory account link', timeout=TIMEOUT)
        app.settle()
        if control == 'btnSubmitDonation':
            # The published page still renders the empty cash form; its action stays disabled.
            expect(app.w(control).locator('button')).to_be_disabled()
        else:
            expect(app.w(control)).to_have_count(0)
        app.shot(f'unprivileged-{page.split()[0].lower()}')
    app = ctx.app('reviewer')  # reviews documents and donations but is not a practitioner
    visit(app, 'Sacrament Release')
    expect(app.w('txtAccessDenied')).to_be_visible(timeout=TIMEOUT)
    expect(app.w('btnIssueRelease')).to_have_count(0)
    app.shot('reviewer-release')
    db.wait("SELECT count(*)>0 FROM public.audit_log WHERE action='auth.denied' AND actor=%s", REVIEWER, want=True)
    assert writes(db) == before, 'a denied visit changed records'


def practitioner_scope(ctx):
    """A practitioner sees release controls; the database limits them to the assigned participant."""
    db = ctx.db
    before = writes(db)
    app = ctx.app('practitioner')
    visit(app, 'Sacrament Release')
    expect(app.w('selMember')).to_be_visible(timeout=TIMEOUT)
    expect(app.w('btnIssueRelease')).to_be_visible(timeout=TIMEOUT)
    expect(app.w('txtAccessDenied')).to_have_count(0)
    app.shot('release-controls')
    access = 'SELECT public.application_member_access(%s,%s::uuid,false)'
    assert db.one(access, 'practitioner@example.com', ASSIGNED) is True
    assert db.one(access, 'practitioner@example.com', UNRELATED) is False
    assert writes(db) == before, 'viewing the release page changed records'


def cash_entry(ctx):
    """One anonymous cash donation through the page is one durable donation and one audit record."""
    db = ctx.db
    mine = 'SELECT count(*) FROM public.donations WHERE notes=%s'
    assert db.one(mine, CASH_NOTE) == 0, 'the fixture database was not reset'
    app = ctx.app('reviewer')
    visit(app, 'Contributor Functions')
    app.choose('selDonationMember', 'Anonymous cash donor')
    app.settle()
    app.fill('inpDonationAmount', '1.37')
    app.fill('inpDonationNotes', CASH_NOTE)
    app.click('btnSubmitDonation')
    db.wait(mine, CASH_NOTE, want=1)
    app.message('Anonymous cash donation recorded (pending review).')
    app.shot('recorded')
    rows = db.all('SELECT d.amount_cents, d.donor_kind, d.status, '
                  "(SELECT count(*) FROM public.audit_log a WHERE a.entity_id=d.donation_id::text "
                  "AND a.action='donation.cash.created' AND lower(a.actor)=%s) "
                  'FROM public.donations d WHERE d.notes=%s', REVIEWER, CASH_NOTE)
    assert rows == [(137, 'anonymous', 'pending_review', 1)], rows


def audit(ctx):
    """The cash action appears on the Audit Log page with its actor, matching the database record."""
    db = ctx.db
    assert db.one("SELECT count(*) FROM public.audit_log WHERE action='donation.cash.created'") == 1, \
        'needs the cash journey'
    app = ctx.app('reviewer')
    visit(app, 'Audit Log')
    row = app.w('tblAuditLog').locator('.tbody .tr').filter(has_text='donation.cash.created')
    expect(row.first).to_be_visible(timeout=TIMEOUT)
    expect(row.first).to_contain_text(REVIEWER)
    app.shot('cash-record')


JOURNEYS = {f.__name__: f for f in (authorization, navigation, role_denial, practitioner_scope, cash_entry, audit)}
