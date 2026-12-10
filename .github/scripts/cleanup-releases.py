"""Prune old GitHub Releases and their version tags, keeping the latest N versions.

Safe by default:
- Only manages non-draft releases matching vX.Y.Z or vX.Y.Z-rN.
- Always preserves the current GitHub `latest` release and any explicitly protected tag.
- Never touches draft releases, non-version releases, or tags newer than the oldest kept release.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import quote

TAG_RE = re.compile(r'^v([0-9]+)\.([0-9]+)\.([0-9]+)(?:-r([0-9]+))?\Z')
REPO_RE = re.compile(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def version_key(tag):
    if not isinstance(tag, str):
        return None
    match = TAG_RE.fullmatch(tag.strip())
    if not match:
        return None
    major, minor, patch, rev = match.groups()
    return (int(major), int(minor), int(patch), int(rev) if rev is not None else 0)


def release_sort_key(item):
    timestamp = item.get('published_at') or item.get('created_at') or ''
    ver = version_key(item.get('tag_name', '')) or (0, 0, 0, 0)
    return (timestamp, ver, int(item.get('id') or 0))


def run_gh(args, allow_not_found=False):
    result = subprocess.run(['gh'] + args, capture_output=True, text=True, encoding='utf-8')
    if result.returncode == 0:
        return result.stdout
    err = result.stderr or ''
    if allow_not_found and ('404' in err or 'Reference does not exist' in err):
        return None
    raise RuntimeError('command failed: gh ' + ' '.join(map(str, args)) + '\n' + err[-4000:])


def api_list(endpoint):
    raw = run_gh(['api', '--paginate', '--slurp', endpoint])
    data = json.loads(raw) if raw.strip() else []
    items = []
    if isinstance(data, list):
        for chunk in data:
            if isinstance(chunk, list):
                items.extend(chunk)
            elif isinstance(chunk, dict):
                items.append(chunk)
    return items


def fetch_latest_release(repository):
    raw = run_gh(['api', 'repos/' + repository + '/releases/latest'], allow_not_found=True)
    return json.loads(raw) if raw and raw.strip() else None


def plan_cleanup(releases, tags, keep, latest_id=None, protect_tags=(), delete_tags=True):
    require(isinstance(keep, int) and keep >= 1, 'keep must be an integer >= 1')
    protect_set = {t.strip() for t in protect_tags if isinstance(t, str) and t.strip()}

    drafts = []
    managed = []
    unmanaged = []
    for item in releases:
        if item.get('draft') is True:
            drafts.append(item)
        elif version_key(item.get('tag_name', '')) is not None:
            managed.append(item)
        else:
            unmanaged.append(item)

    managed.sort(key=release_sort_key, reverse=True)

    protected_ids = {
        item['id']
        for item in managed
        if (latest_id is not None and item.get('id') == latest_id)
        or item.get('tag_name') in protect_set
    }

    kept = list(managed[:keep])
    kept_ids = {item['id'] for item in kept}
    for item in managed[keep:]:
        if item['id'] in protected_ids and item['id'] not in kept_ids:
            kept.append(item)
            kept_ids.add(item['id'])

    # If adding protected releases pushed kept over `keep`, drop the oldest non-protected entries.
    while len(kept) > keep:
        removable = [idx for idx, item in enumerate(kept) if item['id'] not in protected_ids]
        if not removable:
            break
        kept.pop(removable[-1])

    kept.sort(key=release_sort_key, reverse=True)
    kept_ids = {item['id'] for item in kept}
    delete_releases = [item for item in managed if item['id'] not in kept_ids]

    existing_tags = set(tags or ())
    protected_tag_names = set(protect_set)
    for group in (kept, drafts, unmanaged):
        for item in group:
            name = item.get('tag_name')
            if isinstance(name, str) and name:
                protected_tag_names.add(name)

    delete_release_tags = []
    delete_orphan_tags = []
    if delete_tags:
        seen_release_tags = set()
        for item in delete_releases:
            tag = item.get('tag_name', '')
            if not tag or tag in protected_tag_names or tag in seen_release_tags:
                continue
            if tags is None or tag in existing_tags:
                delete_release_tags.append(tag)
                seen_release_tags.add(tag)

        # Clean up older orphan version tags left behind by previously deleted releases.
        # Only remove tags strictly older than the oldest kept release to avoid racing
        # with an in-flight release publish whose tag exists before its draft release.
        if kept and existing_tags:
            oldest_kept_ver = min(version_key(item['tag_name']) for item in kept)
            for tag in existing_tags:
                vk = version_key(tag)
                if vk is None:
                    continue
                if tag in protected_tag_names or tag in seen_release_tags:
                    continue
                if vk < oldest_kept_ver:
                    delete_orphan_tags.append(tag)
            delete_orphan_tags.sort(key=version_key, reverse=True)

    return {
        'kept': kept,
        'delete_releases': delete_releases,
        'delete_release_tags': delete_release_tags,
        'delete_orphan_tags': delete_orphan_tags,
        'skipped_drafts': drafts,
        'skipped_unmanaged': unmanaged,
    }


def format_summary(repository, keep, delete_tags, dry_run, latest_id, plan):
    mode = 'DRY RUN' if dry_run else 'LIVE'
    lines = [
        f'## Release Cleanup ({mode})',
        '',
        f'- Repository: `{repository}`',
        f'- Keep latest: `{keep}`',
        f'- Delete tags: `{"true" if delete_tags else "false"}`',
        f'- Kept releases: `{len(plan["kept"])}`',
        f'- Releases to delete: `{len(plan["delete_releases"])}`',
        f'- Release tags to delete: `{len(plan["delete_release_tags"])}`',
        f'- Older orphan tags to delete: `{len(plan["delete_orphan_tags"])}`',
        '',
    ]
    if plan['kept']:
        lines.append('### Kept Releases')
        lines.append('')
        for item in plan['kept']:
            marker = ' *(latest)*' if latest_id is not None and item.get('id') == latest_id else ''
            ts = item.get('published_at') or item.get('created_at') or '-'
            lines.append(f'- `{item["tag_name"]}` ({ts}){marker}')
        lines.append('')
    if plan['delete_releases']:
        heading = '### Releases to Delete (Dry Run)' if dry_run else '### Deleted Releases'
        lines.append(heading)
        lines.append('')
        for item in plan['delete_releases']:
            ts = item.get('published_at') or item.get('created_at') or '-'
            lines.append(f'- `{item["tag_name"]}` (id={item["id"]}, {ts})')
        lines.append('')
    if plan['delete_release_tags'] or plan['delete_orphan_tags']:
        heading = '### Tags to Delete (Dry Run)' if dry_run else '### Deleted Tags'
        lines.append(heading)
        lines.append('')
        for tag in plan['delete_release_tags']:
            lines.append(f'- `{tag}` (release tag)')
        for tag in plan['delete_orphan_tags']:
            lines.append(f'- `{tag}` (orphan version tag)')
        lines.append('')
    if plan['skipped_drafts'] or plan['skipped_unmanaged']:
        lines.append(
            f'_Skipped {len(plan["skipped_drafts"])} draft(s) and '
            f'{len(plan["skipped_unmanaged"])} non-version release(s)._'
        )
        lines.append('')
    return '\n'.join(lines)


def execute_cleanup(repository, keep, delete_tags=True, dry_run=False, protect_tags=()):
    require(REPO_RE.fullmatch(repository), 'invalid repository name: ' + str(repository))
    require(isinstance(keep, int) and keep >= 1, 'keep must be an integer >= 1')

    releases = api_list(f'repos/{repository}/releases?per_page=100')
    latest = fetch_latest_release(repository)
    latest_id = latest.get('id') if isinstance(latest, dict) else None
    tags = [t['name'] for t in api_list(f'repos/{repository}/tags?per_page=100') if isinstance(t.get('name'), str)] if delete_tags else []

    plan = plan_cleanup(
        releases=releases,
        tags=tags,
        keep=keep,
        latest_id=latest_id,
        protect_tags=protect_tags,
        delete_tags=delete_tags,
    )

    if not dry_run:
        for item in plan['delete_releases']:
            print(f'Deleting release {item["tag_name"]} (id={item["id"]})...')
            run_gh(['api', '--method', 'DELETE', f'repos/{repository}/releases/{item["id"]}'], allow_not_found=True)

        for tag in plan['delete_release_tags'] + plan['delete_orphan_tags']:
            print(f'Deleting tag {tag}...')
            encoded = quote(tag, safe='')
            run_gh(['api', '--method', 'DELETE', f'repos/{repository}/git/refs/tags/{encoded}'], allow_not_found=True)

    summary = format_summary(repository, keep, delete_tags, dry_run, latest_id, plan)
    print(summary)

    summary_path = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary_path:
        with Path(summary_path).open('a', encoding='utf-8') as fh:
            fh.write(summary + '\n')

    return plan


def parse_keep(value):
    try:
        parsed = int(str(value).strip())
    except ValueError as exc:
        raise argparse.ArgumentTypeError('keep must be a positive integer') from exc
    if parsed < 1:
        raise argparse.ArgumentTypeError('keep must be >= 1')
    return parsed


def main(argv=None):
    parser = argparse.ArgumentParser(description='Keep only the latest N published GitHub Releases.')
    parser.add_argument(
        '--repository',
        default=os.environ.get('GITHUB_REPOSITORY', ''),
        help='GitHub repository in owner/name format (defaults to GITHUB_REPOSITORY)',
    )
    parser.add_argument(
        '--keep',
        type=parse_keep,
        default=3,
        help='Number of latest published releases to retain (default: 3, min: 1)',
    )
    parser.add_argument(
        '--delete-tags',
        action='store_true',
        help='Also delete Git tags belonging to removed releases and older orphan version tags',
    )
    parser.add_argument(
        '--dry-run',
        action='store_true',
        help='Preview planned deletions without modifying releases or tags',
    )
    parser.add_argument(
        '--protect-tag',
        action='append',
        default=[],
        help='Extra release/tag name that must never be deleted (repeatable)',
    )
    args = parser.parse_args(argv)
    if not args.repository:
        parser.error('--repository is required when GITHUB_REPOSITORY is not set')

    execute_cleanup(
        repository=args.repository,
        keep=args.keep,
        delete_tags=args.delete_tags,
        dry_run=args.dry_run,
        protect_tags=args.protect_tag,
    )
    return 0


if __name__ == '__main__':
    sys.exit(main())
