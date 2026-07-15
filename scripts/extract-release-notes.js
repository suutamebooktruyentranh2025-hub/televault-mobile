#!/usr/bin/env node
/**
 * Trích xuất nội dung ghi chú phát hành (release notes) cho tag hiện tại.
 *
 * - Ưu tiên 1: Đọc từ docs/releases/vX.Y.Z.md, trích xuất nội dung dưới mục "## 🚀 Chi Tiết Bản Phát Hành"
 * - Ưu tiên 2: Fallback lấy danh sách git commits giữa tag trước và HEAD
 * - Ưu tiên 3: Fallback nội dung mặc định cho TeleVault Mobile
 *
 * Kết quả được ghi ra RELEASE_BODY.md ở thư mục gốc dự án (hoặc đường dẫn `--out`).
 */
'use strict';

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

function readPubspecVersion(rootDir) {
  try {
    const pubspec = fs.readFileSync(path.join(rootDir, 'pubspec.yaml'), 'utf8');
    const match = pubspec.match(/^version:\s*["']?([^\s+#"']+)/m);
    if (match && match[1]) {
      return match[1].trim();
    }
  } catch {
    // Ignore missing/unreadable pubspec.yaml
  }
  return '1.0.0';
}

function parseCliArgs(argv) {
  let tagArg = '';
  let outArg = '';
  for (let i = 0; i < argv.length; i += 1) {
    const cur = argv[i];
    if (cur === '--out' && i + 1 < argv.length) {
      outArg = argv[i + 1];
      i += 1;
    } else if (!cur.startsWith('-') && !tagArg) {
      tagArg = cur;
    }
  }
  return { tagArg, outArg };
}

function isSafeFilename(name) {
  return (
    Boolean(name) &&
    !name.includes('\0') &&
    !name.includes('/') &&
    !name.includes('\\') &&
    !name.includes('..')
  );
}

function extractReleaseNotes(tagName) {
  const rootDir = path.resolve(__dirname, '..');
  const tag = (
    tagName ||
    process.env.TAG_NAME ||
    process.env.GITHUB_REF_NAME ||
    ''
  ).trim();

  const version = tag ? tag.replace(/^v/i, '') : readPubspecVersion(rootDir);
  const normalizedTag = `v${version}`;
  const releasesDir = path.resolve(rootDir, 'docs', 'releases');

  // 1. Thử tìm trong docs/releases/ (chống path traversal qua tag name)
  const candidateFilenames = [
    `${tag}.md`,
    `${normalizedTag}.md`,
    `${version}.md`,
    `${tag}.markdown`,
    `${normalizedTag}.markdown`,
  ].filter(isSafeFilename);

  for (const filename of candidateFilenames) {
    const docPath = path.resolve(releasesDir, path.basename(filename));
    if (!docPath.startsWith(releasesDir + path.sep)) {
      continue;
    }
    if (fs.existsSync(docPath)) {
      const rawContent = fs.readFileSync(docPath, 'utf8').trim();

      const match = rawContent.match(
        /^##\s*(?:🚀\s*)?(?:Chi Tiết Bản Phát Hành|Release Details).*$/im,
      );
      if (match && match.index !== undefined) {
        let extracted = rawContent
          .substring(match.index + match[0].length)
          .trim();
        const checklistMatch = extracted.match(
          /\r?\n(?:---\r?\n+)?##\s*(?:📝\s*)?(?:Quy Trình Phát Hành|Release Checklist).*$/im,
        );
        if (checklistMatch && checklistMatch.index !== undefined) {
          extracted = extracted.substring(0, checklistMatch.index).trim();
        }
        if (extracted) {
          return extracted;
        }
      }

      if (rawContent) {
        return rawContent;
      }
    }
  }

  // 2. Fallback: Lấy git commit logs giữa tag trước và HEAD (safe execFileSync)
  try {
    let prevTag = '';
    try {
      const candidate = execFileSync(
        'git',
        ['describe', '--tags', '--abbrev=0', 'HEAD^'],
        { cwd: rootDir, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] },
      ).trim();
      if (candidate && !candidate.startsWith('-')) {
        prevTag = candidate;
      }
    } catch {
      prevTag = '';
    }

    const logArgs = prevTag
      ? ['log', `${prevTag}..HEAD`, '--pretty=format:- %s', '--']
      : ['log', '-n', '10', '--pretty=format:- %s', '--'];
    const rawLog = execFileSync('git', logArgs, {
      cwd: rootDir,
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
    }).trim();

    if (rawLog) {
      const cleaned = rawLog
        .split('\n')
        .filter(
          (line) =>
            !/-\s*(?:Merge branch|Merge pull request|release:?\s*\d)/i.test(line),
        )
        .join('\n')
        .trim();

      if (cleaned) {
        return `## 🌟 Thay đổi trong ${tag || normalizedTag}\n\n${cleaned}`;
      }
    }
  } catch {
    // Bỏ qua lỗi git (vd repo chỉ có 1 commit)
  }

  // 3. Fallback cuối cùng
  return `## 🌟 TeleVault Mobile ${tag || normalizedTag}\n\n- Bản cập nhật mới cho TeleVault Mobile (${tag || normalizedTag}).`;
}

function main() {
  const rootDir = path.resolve(__dirname, '..');
  const { tagArg, outArg } = parseCliArgs(process.argv.slice(2));
  const notes = extractReleaseNotes(tagArg);
  const outputPath = outArg
    ? path.resolve(outArg)
    : path.join(rootDir, 'RELEASE_BODY.md');
  fs.writeFileSync(outputPath, `${notes}\n`, 'utf8');
  console.log(`[extract-release-notes] Đã tạo ${outputPath}:\n`);
  console.log(notes);
}

if (require.main === module) {
  main();
}

module.exports = { extractReleaseNotes, readPubspecVersion };
