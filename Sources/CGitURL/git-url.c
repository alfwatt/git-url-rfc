/*
 * git-url.c: parse, print and convert git: URLs, as
 * draft-git-uri-scheme.md describes them.
 *
 * Written to git's Documentation/CodingGuidelines, so that it can move into
 * git with few changes:
 *
 *  - struct buf is git's strbuf, and each use is marked "strbuf in git";
 *  - xrealloc(), xmemdupz() and xstrdup() are git's wrapper.c ones;
 *  - error_out() is git's error(), but records the message for the caller
 *    instead of printing it.
 */

#include "git-url.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__GNUC__)
#define GIT_URL_PRINTF(fmt, args) __attribute__((format(printf, fmt, args)))
#else
#define GIT_URL_PRINTF(fmt, args)
#endif

/*
 * How many hex digits a revision has for a web URL to show it as a commit:
 * git's default abbreviation, up to a full SHA-256 name.
 */
#define HEX_SZ_MIN 7
#define HEX_SZ_MAX 64

static void *xrealloc(void *ptr, size_t size)
{
	void *ret = realloc(ptr, size ? size : 1);

	if (!ret) {
		fputs("fatal: git-url: out of memory\n", stderr);
		abort();
	}
	return ret;
}

static char *xmemdupz(const char *data, size_t len)
{
	char *ret = (char *)xrealloc(NULL, len + 1);

	if (len)
		memcpy(ret, data, len);
	ret[len] = '\0';
	return ret;
}

static char *xstrdup(const char *str)
{
	return xmemdupz(str, strlen(str));
}

/* strbuf in git */
struct buf {
	size_t alloc;
	size_t len;
	char *buf;
};

static void buf_init(struct buf *sb)
{
	sb->alloc = 0;
	sb->len = 0;
	sb->buf = NULL;
}

static void buf_release(struct buf *sb)
{
	free(sb->buf);
	buf_init(sb);
}

static const char *buf_str(const struct buf *sb)
{
	return sb->buf ? sb->buf : "";
}

static void buf_add(struct buf *sb, const char *data, size_t len)
{
	if (sb->len + len + 1 > sb->alloc) {
		sb->alloc = (sb->len + len + 1) * 3 / 2 + 16;
		sb->buf = (char *)xrealloc(sb->buf, sb->alloc);
	}
	if (len)
		memcpy(sb->buf + sb->len, data, len);
	sb->len += len;
	sb->buf[sb->len] = '\0';
}

static void buf_addstr(struct buf *sb, const char *str)
{
	buf_add(sb, str, strlen(str));
}

static void buf_addch(struct buf *sb, int c)
{
	char ch = (char)c;

	buf_add(sb, &ch, 1);
}

static void buf_addnum(struct buf *sb, unsigned long n)
{
	char num[24];

	snprintf(num, sizeof(num), "%lu", n);
	buf_addstr(sb, num);
}

static void buf_setlen(struct buf *sb, size_t len)
{
	sb->len = len;
	if (sb->buf)
		sb->buf[len] = '\0';
}

/* Hand the string to the caller, who frees it; `sb` is left empty. */
static char *buf_detach(struct buf *sb)
{
	char *ret = sb->buf ? sb->buf : xstrdup("");

	buf_init(sb);
	return ret;
}

GIT_URL_PRINTF(2, 3)
static int error_out(struct git_url_error *err, const char *fmt, ...)
{
	va_list ap;
	int len;

	if (!err)
		return -1;
	free(err->message);
	va_start(ap, fmt);
	len = vsnprintf(NULL, 0, fmt, ap);
	va_end(ap);
	if (len < 0)
		len = 0;
	err->message = (char *)xrealloc(NULL, (size_t)len + 1);
	va_start(ap, fmt);
	vsnprintf(err->message, (size_t)len + 1, fmt, ap);
	va_end(ap);
	return -1;
}

static int starts_with_icase(const char *str, const char *prefix)
{
	for (; *prefix; str++, prefix++) {
		int c = (unsigned char)*str;

		if (c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		if (c != *prefix)
			return 0;
	}
	return 1;
}

static int ends_with(const char *str, size_t len, const char *suffix)
{
	size_t suffix_len = strlen(suffix);

	return len >= suffix_len &&
		!memcmp(str + len - suffix_len, suffix, suffix_len);
}

/*
 * Character classes, from RFC 3986.  ASCII only, so that they don't
 * depend on the locale.
 */

static int is_alpha(int c)
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

static int is_digit(int c)
{
	return c >= '0' && c <= '9';
}

static int hex_value(int c)
{
	if (is_digit(c))
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

static int is_unreserved(int c)
{
	return is_alpha(c) || is_digit(c) ||
		c == '-' || c == '.' || c == '_' || c == '~';
}

static int is_sub_delim(int c)
{
	return c && strchr("!$&'()*+,;=", c);
}

/* RFC 3986 pchar, without its pct-encoded: a character in a segment */
static int is_pchar(int c)
{
	return is_unreserved(c) || is_sub_delim(c) || c == ':' || c == '@';
}

static int is_path_char(int c)
{
	return is_pchar(c) || c == '/';
}

static int is_rev_char(int c)
{
	return is_path_char(c) && c != ':';
}

static int is_query_char(int c)
{
	return is_pchar(c) || c == '/' || c == '?';
}

/* What a hint's name or value is printed with, unescaped. */
static int is_param_char(int c)
{
	return is_query_char(c) && c != '&' && c != '=' && c != '+';
}

static int is_host_char(int c)
{
	return is_unreserved(c) || is_sub_delim(c);
}

/*
 * Percent-decode the `len` characters at `s` onto `out`.  Each one must be
 * one that ok() allows, or a %XX escape, and none may decode to a control
 * character.  `what` names the part of the URL for the error message.
 */
static int decode(struct buf *out, const char *s, size_t len,
		  int (*ok)(int), const char *what,
		  struct git_url_error *err)
{
	for (size_t i = 0; i < len; i++) {
		int c = (unsigned char)s[i];

		if (c == '%') {
			int hi, lo;

			if (i + 2 >= len)
				return error_out(err, "incomplete %%-escape in the %s",
						 what);
			hi = hex_value((unsigned char)s[i + 1]);
			lo = hex_value((unsigned char)s[i + 2]);
			if (hi < 0 || lo < 0)
				return error_out(err, "bad %%-escape '%.3s' in the %s",
						 s + i, what);
			c = hi * 16 + lo;
			if (c < 0x20 || c == 0x7f)
				return error_out(err, "control character %%%02X in the %s",
						 c, what);
			i += 2;
		} else if (!ok(c)) {
			if (c > 0x20 && c < 0x7f)
				return error_out(err, "'%c' in the %s must be written %%%02X",
						 c, what, c);
			return error_out(err, "byte 0x%02X in the %s must be %%-escaped",
					 c, what);
		}
		buf_addch(out, c);
	}
	return 0;
}

static void encode_mem(struct buf *out, const char *s, size_t len,
		       int (*ok)(int))
{
	static const char hex[] = "0123456789ABCDEF";

	for (size_t i = 0; i < len; i++) {
		int c = (unsigned char)s[i];

		if (ok(c)) {
			buf_addch(out, c);
		} else {
			buf_addch(out, '%');
			buf_addch(out, hex[c >> 4]);
			buf_addch(out, hex[c & 15]);
		}
	}
}

static void encode(struct buf *out, const char *s, int (*ok)(int))
{
	encode_mem(out, s, strlen(s), ok);
}

static const char *segment_end(const char *s)
{
	while (*s && *s != '/')
		s++;
	return s;
}

static int is_dot_segment(const char *s, size_t len)
{
	return (len == 1 && s[0] == '.') ||
		(len == 2 && s[0] == '.' && s[1] == '.');
}

/* A path ending in '/' is a folder; without one it is a file. */
static int is_folder(const char *path)
{
	size_t len = strlen(path);

	return len && path[len - 1] == '/';
}

/*
 * Check a decoded path or revision: it isn't empty, and no segment is
 * empty, "." or "..", which RFC 3986 normalisation would remove.  A path,
 * though not a revision, may end with "/", which makes it a folder.
 */
static int check_segments(const char *path, const char *what, int folder,
			  struct git_url_error *err)
{
	const char *p = path;

	if (!*path)
		return error_out(err, "the %s is empty", what);
	for (;;) {
		const char *end = segment_end(p);
		size_t len = end - p;

		if (!len)
			return error_out(err, "the %s has an empty segment", what);
		if (is_dot_segment(p, len))
			return error_out(err, "the %s has a '%.*s' segment",
					 what, (int)len, p);
		if (!*end || (folder && !end[1]))
			break;
		p = end + 1;
	}
	return 0;
}

/*
 * Check one side of a range, the `len` bytes at `rev`, by the rules a
 * revision on its own follows; `which` is "first" or "second".
 */
static int check_range_end(const char *rev, size_t len, const char *which,
			   struct git_url_error *err)
{
	char *end = xmemdupz(rev, len);
	char what[40];
	int ret;

	snprintf(what, sizeof(what), "%s revision of the range", which);
	if (*end == '-' || *end == '/')
		ret = error_out(err, "the %s can't start with '%c'", what, *end);
	else if (end[len - 1] == '/')
		ret = error_out(err, "the %s can't end with '/'", what);
	else
		ret = check_segments(end, what, 0, err);
	free(end);
	return ret;
}

/*
 * Check a decoded revision and find whether it is a range.  Ref names
 * can't contain ':' or "..", or start with '-' or '/'
 * (git check-ref-format), so neither can a revision here, nor either side
 * of a range.
 */
static int check_rev(const char *rev, enum git_url_range *range,
		     struct git_url_error *err)
{
	const char *dots, *right;

	*range = GIT_URL_RANGE_NONE;
	if (!*rev)
		return error_out(err, "the revision is empty");
	if (*rev == '-')
		return error_out(err, "a revision can't start with '-'");
	if (*rev == '/')
		return error_out(err, "a revision can't start with '/'");
	if (strchr(rev, ':'))
		return error_out(err, "a revision can't contain ':'");

	dots = strstr(rev, "..");
	if (!dots)
		return check_segments(rev, "revision", 0, err);
	if (dots[2] == '.') {
		*range = GIT_URL_RANGE_THREE_DOT;
		right = dots + 3;
	} else {
		*range = GIT_URL_RANGE_TWO_DOT;
		right = dots + 2;
	}
	if (dots == rev || !*right)
		return error_out(err, "a range needs a revision on each side");
	if (*right == '.' || strstr(right, ".."))
		return error_out(err, "a range has one '..' or '...'");
	if (check_range_end(rev, dots - rev, "first", err) ||
	    check_range_end(right, strlen(right), "second", err))
		return -1;
	return 0;
}

static int is_object_name(const char *rev)
{
	size_t len = 0;

	for (; rev[len]; len++)
		if (hex_value((unsigned char)rev[len]) < 0)
			return 0;
	return len >= HEX_SZ_MIN && len <= HEX_SZ_MAX;
}

void git_url_init(struct git_url *url)
{
	memset(url, 0, sizeof(*url));
	url->form = GIT_URL_CURRENT;
	url->separator = GIT_URL_SEP_NONE;
	url->range = GIT_URL_RANGE_NONE;
}

void git_url_release(struct git_url *url)
{
	free(url->host);
	free(url->repo);
	free(url->rev);
	free(url->path);
	for (size_t i = 0; i < url->params_nr; i++) {
		free(url->params[i].name);
		free(url->params[i].value);
	}
	free(url->params);
}

void git_url_clear(struct git_url *url)
{
	git_url_release(url);
	git_url_init(url);
}

void git_url_error_init(struct git_url_error *err)
{
	err->message = NULL;
}

void git_url_error_release(struct git_url_error *err)
{
	free(err->message);
	err->message = NULL;
}

const char *git_url_param(const struct git_url *url, const char *name)
{
	for (size_t i = 0; i < url->params_nr; i++)
		if (!strcmp(url->params[i].name, name))
			return url->params[i].value;
	return NULL;
}

static void add_param(struct git_url *url, char *name, char *value)
{
	if (url->params_nr == url->params_alloc) {
		url->params_alloc = url->params_alloc ?
			url->params_alloc * 2 : 4;
		url->params = (struct git_url_param *)xrealloc(url->params,
				url->params_alloc * sizeof(*url->params));
	}
	url->params[url->params_nr].name = name;
	url->params[url->params_nr].value = value;
	url->params_nr++;
}

/* Parsing */

/* RFC 3986 IPv4address: four dec-octets, without leading zeros */
static int is_ipv4(const char *p, const char *end)
{
	for (int parts = 0; parts < 4; parts++) {
		const char *start;
		int n = 0;

		if (parts && (p == end || *p++ != '.'))
			return 0;
		start = p;
		while (p < end && is_digit((unsigned char)*p) && p - start < 3)
			n = n * 10 + (*p++ - '0');
		if (p == start || n > 255 || (p - start > 1 && *start == '0'))
			return 0;
	}
	return p == end;
}

/* RFC 3986 IPv6address: eight groups, or fewer with one "::" */
static int is_ipv6(const char *p, const char *end)
{
	int groups = 0, compressed = 0;

	if (end - p >= 2 && p[0] == ':' && p[1] == ':') {
		compressed = 1;
		p += 2;
	} else if (p < end && *p == ':') {
		return 0;
	}
	while (p < end) {
		const char *q = p;

		while (q < end && q - p < 5 &&
		       hex_value((unsigned char)*q) >= 0)
			q++;
		if (q < end && *q == '.') {
			if (!is_ipv4(p, end))
				return 0;
			groups += 2;
			break;
		}
		if (q == p || q - p > 4)
			return 0;
		groups++;
		if (q == end)
			break;
		if (*q != ':' || q + 1 == end)
			return 0;
		p = q + 1;
		if (*p == ':') {
			if (compressed)
				return 0;
			compressed = 1;
			p++;
		}
	}
	return compressed ? groups <= 7 : groups == 8;
}

/* git-host [ ":" port ]; git-host = "[" IPv6address "]" / reg-name */
static int parse_host(struct git_url *url, const char *s, const char *end,
		      struct git_url_error *err)
{
	const char *host_end;
	unsigned long port = 0;

	if (memchr(s, '@', end - s))
		return error_out(err, "a git: URL can't name a user");
	if (*s == '[') {
		host_end = (const char *)memchr(s, ']', end - s);
		if (!host_end || !is_ipv6(s + 1, host_end))
			return error_out(err, "bad IPv6 address in the host");
		host_end++;
	} else {
		for (host_end = s; host_end < end && *host_end != ':';
		     host_end++)
			if (!is_host_char((unsigned char)*host_end))
				return error_out(err, "'%c' can't be in the host",
						 *host_end);
		if (host_end == s)
			return error_out(err, "the host is empty");
	}
	if (host_end < end) {
		const char *p = host_end + 1;

		if (*host_end != ':' || p == end || *p == '0' || end - p > 5)
			return error_out(err, "bad port in the authority");
		for (; p < end; p++) {
			if (!is_digit((unsigned char)*p))
				return error_out(err, "bad port in the authority");
			port = port * 10 + (*p - '0');
		}
		if (!port || port > 65535)
			return error_out(err, "the port is out of range");
	}

	url->host = xmemdupz(s, host_end - s);
	for (char *p = url->host; *p; p++)
		if (*p >= 'A' && *p <= 'Z')
			*p += 'a' - 'A';
	url->port = (unsigned int)port;
	return 0;
}

static int parse_path(struct git_url *url, const char *s, const char *end,
		      struct git_url_error *err)
{
	struct buf path;	/* strbuf in git */

	buf_init(&path);
	if (decode(&path, s, end - s, is_path_char, "path", err) ||
	    check_segments(buf_str(&path), "path", 1, err)) {
		buf_release(&path);
		return -1;
	}
	url->path = buf_detach(&path);
	return 0;
}

/* object = rev [ ":" path ] */
static int parse_object(struct git_url *url, const char *s, const char *end,
			struct git_url_error *err)
{
	const char *colon = (const char *)memchr(s, ':', end - s);
	struct buf rev;	/* strbuf in git */

	buf_init(&rev);
	if (decode(&rev, s, (colon ? colon : end) - s, is_rev_char,
		   "revision", err) ||
	    check_rev(buf_str(&rev), &url->range, err)) {
		buf_release(&rev);
		return -1;
	}
	url->rev = buf_detach(&rev);
	if (!colon)
		return 0;
	if (url->range != GIT_URL_RANGE_NONE)
		return error_out(err, "a path is at one revision, not a range");
	return parse_path(url, colon + 1, end, err);
}

/*
 * After git:, with no authority: the current repository.
 *
 *   current = object / "+/" path
 */
static int parse_current(struct git_url *url, const char *s, const char *end,
			 struct git_url_error *err)
{
	url->form = GIT_URL_CURRENT;
	if (s == end)
		return error_out(err, "git: alone names nothing");
	if (*s == '/')
		return error_out(err, "git:/ must be git:// or git:///");
	if (*s == ':')
		return error_out(err, "git::<path> would be git's index; "
				 "write git:+/<path> for a path at HEAD");
	if (end - s >= 2 && s[0] == '+' && s[1] == '/') {
		url->separator = GIT_URL_SEP_PATH;
		return parse_path(url, s + 2, end, err);
	}
	url->separator = GIT_URL_SEP_OBJECT;
	return parse_object(url, s, end, err);
}

/*
 * Check a decoded folder name in the repository path.  A raw "-" or "+"
 * is a separator and never gets here, but "%2D" decodes to "-", which
 * RFC 3986 says is the same, so it is refused; "%2B" is a folder named
 * "+".
 */
static int check_repo_segment(const char *seg, size_t len,
			      struct git_url_error *err)
{
	if (memchr(seg, '/', len))
		return error_out(err, "a folder in the repository path "
				 "can't contain '/'");
	if (len == 1 && *seg == '-')
		return error_out(err, "a repository whose path has a folder "
				 "named '-' can't be named by a git: URL");
	if (is_dot_segment(seg, len))
		return error_out(err, "the repository path has a '%.*s' segment",
				 (int)len, seg);
	return 0;
}

/*
 * After git://: an authority, the repository path, and then the first
 * "/-/" or "/+/" ends the repository.
 *
 *   "//" [ host [ ":" port ] ] repo [ "/-/" object / "/+/" path ]
 */
static int parse_authority(struct git_url *url, const char *s,
			   const char *end, struct git_url_error *err)
{
	const char *slash = (const char *)memchr(s, '/', end - s);
	const char *p, *rest = NULL;
	struct buf repo, seg;	/* strbuf in git */
	int marker = 0, ret = 0;

	if (slash == s) {
		url->form = GIT_URL_LOCAL;
	} else {
		url->form = GIT_URL_REMOTE;
		if (parse_host(url, s, slash ? slash : end, err))
			return -1;
	}
	if (!slash)
		return error_out(err, "the URL has no repository path");

	buf_init(&repo);
	buf_init(&seg);
	for (p = slash; p < end; ) {
		const char *name = p + 1;
		const char *name_end =
			(const char *)memchr(name, '/', end - name);
		size_t len;

		if (!name_end)
			name_end = end;
		len = name_end - name;
		if (len == 1 && (*name == '-' || *name == '+')) {
			marker = *name;
			if (name_end + 1 >= end) {
				ret = error_out(err, "nothing follows '/%c/'", marker);
				goto out;
			}
			rest = name_end + 1;
			break;
		}
		if (!len) {
			ret = error_out(err, name_end == end ?
					"the repository path ends with '/'" :
					"the repository path has an empty segment");
			goto out;
		}
		buf_setlen(&seg, 0);
		if (decode(&seg, name, len, is_pchar, "repository path", err) ||
		    check_repo_segment(buf_str(&seg), seg.len, err)) {
			ret = -1;
			goto out;
		}
		buf_addch(&repo, '/');
		buf_add(&repo, buf_str(&seg), seg.len);
		p = name_end;
	}
	if (!repo.len) {
		ret = error_out(err, "the repository path is empty");
		goto out;
	}
	url->repo = buf_detach(&repo);

	if (marker == '-') {
		url->separator = GIT_URL_SEP_OBJECT;
		ret = parse_object(url, rest, end, err);
	} else if (marker == '+') {
		url->separator = GIT_URL_SEP_PATH;
		ret = parse_path(url, rest, end, err);
	}
out:
	buf_release(&repo);
	buf_release(&seg);
	return ret;
}

/* hints = hint *( "&" hint ); hint = name [ "=" value ] */
static int parse_query(struct git_url *url, const char *s, const char *end,
		       struct git_url_error *err)
{
	struct buf name, value;	/* strbuf in git */
	int ret = 0;

	if (s == end)
		return error_out(err, "the query is empty");
	buf_init(&name);
	buf_init(&value);
	for (;;) {
		const char *amp = (const char *)memchr(s, '&', end - s);
		const char *eq;

		if (!amp)
			amp = end;
		eq = (const char *)memchr(s, '=', amp - s);
		if (amp == s || eq == s) {
			ret = error_out(err, "the query has a hint with no name");
			break;
		}
		if (decode(&name, s, (eq ? eq : amp) - s, is_query_char,
			   "query", err) ||
		    (eq && decode(&value, eq + 1, amp - eq - 1, is_query_char,
				  "query", err))) {
			ret = -1;
			break;
		}
		add_param(url, buf_detach(&name), buf_detach(&value));
		if (amp == end)
			break;
		s = amp + 1;
	}
	buf_release(&name);
	buf_release(&value);
	return ret;
}

/* A line number: no leading zero, at most nine digits. */
static int parse_line(const char **sp, const char *end, unsigned long *out)
{
	const char *s = *sp;
	unsigned long n = 0;

	if (s == end || *s < '1' || *s > '9')
		return -1;
	for (; s < end && is_digit((unsigned char)*s); s++) {
		if (s - *sp == 9)
			return -1;
		n = n * 10 + (*s - '0');
	}
	*sp = s;
	*out = n;
	return 0;
}

/* anchor = "L" line [ "-L" line ] */
static int parse_anchor(struct git_url *url, const char *s, const char *end,
			struct git_url_error *err)
{
	const char *p = s;

	if (p == end || *p++ != 'L' || parse_line(&p, end, &url->line_start))
		goto bad;
	if (p == end)
		return 0;
	if (end - p < 3 || p[0] != '-' || p[1] != 'L')
		goto bad;
	p += 2;
	if (parse_line(&p, end, &url->line_end) || p != end)
		goto bad;
	if (url->line_end <= url->line_start)
		return error_out(err, "a line range must end after it starts");
	return 0;
bad:
	return error_out(err, "the fragment must be a line anchor, "
			 "#L<n> or #L<n>-L<m>");
}

int git_url_parse(struct git_url *url, const char *str,
		  struct git_url_error *err)
{
	const char *hier, *hier_end, *end, *query, *fragment;
	int ret;

	git_url_clear(url);
	if (!str || !starts_with_icase(str, "git:"))
		return error_out(err, "not a git: URL");
	hier = str + 4;
	fragment = strchr(hier, '#');
	end = fragment ? fragment : hier + strlen(hier);
	query = (const char *)memchr(hier, '?', end - hier);
	hier_end = query ? query : end;

	if (hier_end - hier >= 2 && hier[0] == '/' && hier[1] == '/')
		ret = parse_authority(url, hier + 2, hier_end, err);
	else
		ret = parse_current(url, hier, hier_end, err);
	if (!ret && query)
		ret = parse_query(url, query + 1, end, err);
	if (!ret && fragment) {
		if (!url->path)
			ret = error_out(err, "a line anchor needs a path");
		else if (is_folder(url->path))
			ret = error_out(err, "a line anchor needs a file, "
					"not a folder");
		else
			ret = parse_anchor(url, fragment + 1,
					   fragment + strlen(fragment), err);
	}
	if (ret)
		git_url_clear(url);
	return ret;
}

/* Printing */

/* The repository path, with a folder named "+" written "%2B". */
static void format_repo(struct buf *out, const char *repo, size_t len)
{
	const char *p = repo, *end = repo + len;

	while (p < end) {
		const char *name = p + 1;
		const char *name_end = name;

		while (name_end < end && *name_end != '/')
			name_end++;
		buf_addch(out, '/');
		if (name_end - name == 1 && *name == '+')
			buf_addstr(out, "%2B");
		else
			encode_mem(out, name, name_end - name, is_pchar);
		p = name_end;
	}
}

static int check_fields(const struct git_url *url, struct git_url_error *err)
{
	switch (url->form) {
	case GIT_URL_CURRENT:
		if (url->host || url->repo)
			return error_out(err, "the current repository has no "
					 "host or repository path");
		if (url->separator == GIT_URL_SEP_NONE)
			return error_out(err, "git: alone names nothing");
		break;
	case GIT_URL_LOCAL:
		if (url->host)
			return error_out(err, "a local repository has no host");
		/* fallthrough */
	case GIT_URL_REMOTE:
		if (!url->repo || *url->repo != '/')
			return error_out(err, "the repository path must start "
					 "with '/'");
		if (url->form == GIT_URL_REMOTE && !url->host)
			return error_out(err, "a remote repository needs a host");
		for (const char *p = url->repo; *p; ) {
			const char *name = p + 1, *end = segment_end(name);

			if (end > name &&
			    check_repo_segment(name, end - name, err))
				return -1;
			p = end;
		}
		break;
	default:
		return error_out(err, "unknown form %d", (int)url->form);
	}
	if (url->port && url->form != GIT_URL_REMOTE)
		return error_out(err, "only a remote repository has a port");

	switch (url->separator) {
	case GIT_URL_SEP_NONE:
		if (url->rev || url->path)
			return error_out(err, "a revision or path needs a "
					 "separator");
		break;
	case GIT_URL_SEP_OBJECT:
		if (!url->rev)
			return error_out(err, "/-/ needs a revision");
		break;
	case GIT_URL_SEP_PATH:
		if (url->rev || !url->path)
			return error_out(err, "/+/ takes a path and no revision");
		break;
	default:
		return error_out(err, "unknown separator %d",
				 (int)url->separator);
	}
	return 0;
}

static int format_url(const struct git_url *url, struct buf *out,
		      struct git_url_error *err)
{
	if (check_fields(url, err))
		return -1;

	buf_addstr(out, "git:");
	if (url->form != GIT_URL_CURRENT) {
		buf_addstr(out, "//");
		if (url->host)
			buf_addstr(out, url->host);
		if (url->port) {
			buf_addch(out, ':');
			buf_addnum(out, url->port);
		}
		format_repo(out, url->repo, strlen(url->repo));
	}

	if (url->separator == GIT_URL_SEP_OBJECT) {
		const char *rev = url->rev;

		if (url->form != GIT_URL_CURRENT) {
			buf_addstr(out, "/-/");
		} else if (rev[0] == '+' && rev[1] == '/') {
			/* or it would read as git:+/<path> */
			buf_addstr(out, "%2B");
			rev++;
		}
		encode(out, rev, is_rev_char);
		if (url->path) {
			buf_addch(out, ':');
			encode(out, url->path, is_path_char);
		}
	} else if (url->separator == GIT_URL_SEP_PATH) {
		buf_addstr(out, url->form == GIT_URL_CURRENT ? "+/" : "/+/");
		encode(out, url->path, is_path_char);
	}

	for (size_t i = 0; i < url->params_nr; i++) {
		buf_addch(out, i ? '&' : '?');
		encode(out, url->params[i].name, is_param_char);
		if (url->params[i].value && *url->params[i].value) {
			buf_addch(out, '=');
			encode(out, url->params[i].value, is_param_char);
		}
	}

	if (url->line_start) {
		buf_addstr(out, "#L");
		buf_addnum(out, url->line_start);
		if (url->line_end) {
			buf_addstr(out, "-L");
			buf_addnum(out, url->line_end);
		}
	} else if (url->line_end) {
		return error_out(err, "a line range needs its first line");
	}
	return 0;
}

static int same_str(const char *a, const char *b)
{
	return (!a || !*a) ? (!b || !*b) : (b && !strcmp(a, b));
}

static int same_host(const char *a, const char *b)
{
	if (!a || !b)
		return !a && !b;
	for (; *a && *b; a++, b++) {
		int ca = (*a >= 'A' && *a <= 'Z') ? *a + 'a' - 'A' : *a;
		int cb = (*b >= 'A' && *b <= 'Z') ? *b + 'a' - 'A' : *b;

		if (ca != cb)
			return 0;
	}
	return *a == *b;
}

/* Whether two URLs name the same thing; `range` follows from `rev`. */
static int same_url(const struct git_url *a, const struct git_url *b)
{
	if (a->form != b->form || a->separator != b->separator ||
	    a->port != b->port || a->line_start != b->line_start ||
	    a->line_end != b->line_end || a->params_nr != b->params_nr ||
	    !same_host(a->host, b->host) || !same_str(a->repo, b->repo) ||
	    !same_str(a->rev, b->rev) || !same_str(a->path, b->path))
		return 0;
	for (size_t i = 0; i < a->params_nr; i++)
		if (!same_str(a->params[i].name, b->params[i].name) ||
		    !same_str(a->params[i].value, b->params[i].value))
			return 0;
	return 1;
}

int git_url_format(const struct git_url *url, char **out,
		   struct git_url_error *err)
{
	struct buf sb;	/* strbuf in git */
	struct git_url check;

	*out = NULL;
	buf_init(&sb);
	if (format_url(url, &sb, err)) {
		buf_release(&sb);
		return -1;
	}
	/*
	 * Whatever filled in `url`, print only what parses back into it:
	 * a host with '/' in it, say, would otherwise print as another URL.
	 */
	git_url_init(&check);
	if (git_url_parse(&check, buf_str(&sb), err) ||
	    (!same_url(url, &check) &&
	     error_out(err, "'%s' doesn't parse back into the same URL",
		       buf_str(&sb)))) {
		git_url_release(&check);
		buf_release(&sb);
		return -1;
	}
	git_url_release(&check);
	*out = buf_detach(&sb);
	return 0;
}

/* Converting from clone addresses and web URLs */

/*
 * Print `tmp` and parse it again into `url`, so that what a conversion
 * makes is checked and normalised as any git: URL is.  `tmp` is cleared.
 */
static int finish(struct git_url *url, struct git_url *tmp,
		  struct git_url_error *err)
{
	char *str;
	int ret = git_url_format(tmp, &str, err);

	git_url_clear(tmp);
	if (ret) {
		git_url_clear(url);
		return -1;
	}
	ret = git_url_parse(url, str, err);
	free(str);
	return ret;
}

/*
 * Drop trailing '/'s, then ".git" from a remote path, or a "/.git" folder
 * from a local one (where "app.git" is a bare repository's real name),
 * then trailing '/'s again.
 */
static void trim_repo(struct buf *path, int local)
{
	while (path->len > 1 && path->buf[path->len - 1] == '/')
		buf_setlen(path, path->len - 1);
	if (ends_with(buf_str(path), path->len, local ? "/.git" : ".git"))
		buf_setlen(path, path->len - (local ? 5 : 4));
	while (path->len > 1 && path->buf[path->len - 1] == '/')
		buf_setlen(path, path->len - 1);
}

static int clone_local(struct git_url *tmp, const char *path, size_t len,
		       struct git_url_error *err)
{
	struct buf repo;	/* strbuf in git */

	buf_init(&repo);
	for (size_t i = 0; i < len; i++)
		if (path[i] != '/' || !repo.len ||
		    repo.buf[repo.len - 1] != '/')
			buf_addch(&repo, path[i]);
	trim_repo(&repo, 1);
	if (repo.len <= 1) {
		buf_release(&repo);
		return error_out(err, "no repository path in '%.*s'",
				 (int)len, path);
	}
	tmp->form = GIT_URL_LOCAL;
	tmp->repo = buf_detach(&repo);
	return 0;
}

/*
 * Find the host in an authority, [user@]host[:port].  Returns a pointer
 * past it, at ':' or `end`.
 */
static const char *find_host(const char *auth, const char *end,
			     const char **host)
{
	const char *p;

	*host = auth;
	for (p = auth; p < end; p++)
		if (*p == '@')
			*host = p + 1;
	p = *host;
	if (p < end && *p == '[') {
		const char *close = (const char *)memchr(p, ']', end - p);

		return close ? close + 1 : end;
	}
	while (p < end && *p != ':')
		p++;
	return p;
}

/*
 * A remote clone address, its authority and path already split.  The
 * path of a URL is percent-decoded; an scp-style path isn't a URL.
 */
static int clone_remote(struct git_url *tmp, const char *auth,
			const char *auth_end, const char *path,
			const char *path_end, int is_url,
			struct git_url_error *err)
{
	const char *host, *host_end = find_host(auth, auth_end, &host);
	struct buf repo;	/* strbuf in git */

	if (host_end == host)
		return error_out(err, "no host in '%.*s'",
				 (int)(auth_end - auth), auth);
	buf_init(&repo);
	if (host_end < auth_end && *host_end == ':') {
		const char *p = host_end + 1;

		while (p < auth_end && is_digit((unsigned char)*p))
			p++;
		if (p < auth_end) {
			/* ssh://host:owner/app, as npm writes it */
			buf_addch(&repo, '/');
			buf_add(&repo, host_end + 1, auth_end - host_end - 1);
		}
		/* otherwise a port, which is dropped */
	}
	if (path < path_end && *path != '/')
		buf_addch(&repo, '/');
	if (is_url) {
		if (decode(&repo, path, path_end - path, is_query_char,
			   "clone address", err)) {
			buf_release(&repo);
			return -1;
		}
	} else {
		buf_add(&repo, path, path_end - path);
	}
	trim_repo(&repo, 0);
	if (repo.len <= 1) {
		buf_release(&repo);
		return error_out(err, "no repository path in the clone address");
	}
	tmp->form = GIT_URL_REMOTE;
	tmp->host = xmemdupz(host, host_end - host);
	for (char *p = tmp->host; *p; p++)
		if (*p >= 'A' && *p <= 'Z')
			*p += 'a' - 'A';
	tmp->repo = buf_detach(&repo);
	return 0;
}

/* An npm-style #<commit-ish> after a clone address. */
static int clone_ref(struct git_url *tmp, const char *ref,
		     struct git_url_error *err)
{
	struct buf rev;	/* strbuf in git */

	if (starts_with_icase(ref, "semver:"))
		return error_out(err, "#semver: is a range of versions, "
				 "not a revision");
	buf_init(&rev);
	if (decode(&rev, ref, strlen(ref), is_query_char, "revision", err)) {
		buf_release(&rev);
		return -1;
	}
	tmp->separator = GIT_URL_SEP_OBJECT;
	tmp->rev = buf_detach(&rev);
	return 0;
}

static int clone_url(struct git_url *tmp, const char *address,
		     const char *scheme_end, struct git_url_error *err)
{
	const char *rest = scheme_end + 3, *end, *fragment, *slash;
	char scheme[16];
	size_t len = scheme_end - address;
	int ret;

	if (len >= sizeof(scheme))
		return error_out(err, "unknown transport '%.*s'",
				 (int)len, address);
	for (size_t i = 0; i < len; i++) {
		int c = (unsigned char)address[i];

		scheme[i] = (char)(c >= 'A' && c <= 'Z' ? c + 'a' - 'A' : c);
	}
	scheme[len] = '\0';

	fragment = strchr(rest, '#');
	end = fragment ? fragment : rest + strlen(rest);
	if (memchr(rest, '?', end - rest))
		return error_out(err, "a clone address has no query");
	slash = (const char *)memchr(rest, '/', end - rest);
	if (!slash)
		slash = end;

	if (!strcmp(scheme, "file") || !strcmp(scheme, "git+file")) {
		struct buf path;	/* strbuf in git */

		if (slash != rest &&
		    !(slash - rest == 9 && starts_with_icase(rest, "localhost")))
			return error_out(err, "file:// names a path on this "
					 "computer, not on '%.*s'",
					 (int)(slash - rest), rest);
		buf_init(&path);
		ret = decode(&path, slash, end - slash, is_query_char,
			     "clone address", err);
		if (!ret)
			ret = clone_local(tmp, buf_str(&path), path.len, err);
		buf_release(&path);
	} else if (!strcmp(scheme, "https") || !strcmp(scheme, "http") ||
		   !strcmp(scheme, "ssh") || !strcmp(scheme, "git") ||
		   !strcmp(scheme, "git+https") || !strcmp(scheme, "git+http") ||
		   !strcmp(scheme, "git+ssh") || !strcmp(scheme, "ssh+git")) {
		ret = clone_remote(tmp, rest, slash, slash, end, 1, err);
	} else {
		return error_out(err, "unknown transport '%s'", scheme);
	}
	if (!ret && fragment)
		ret = clone_ref(tmp, fragment + 1, err);
	return ret;
}

int git_url_from_clone(struct git_url *url, const char *address,
		       struct git_url_error *err)
{
	struct git_url tmp;
	const char *scheme_end, *colon, *slash;
	int ret;

	git_url_init(&tmp);
	if (!address || !*address)
		ret = error_out(err, "the clone address is empty");
	else if (*address == '/')
		ret = clone_local(&tmp, address, strlen(address), err);
	else if (*address == '~')
		ret = error_out(err, "expand '~' in '%s' first", address);
	else if ((scheme_end = strstr(address, "://")))
		ret = clone_url(&tmp, address, scheme_end, err);
	else if ((colon = strchr(address, ':')) &&
		 (!(slash = strchr(address, '/')) || colon < slash))
		/* scp-style [user@]host:path */
		ret = clone_remote(&tmp, address, colon, colon + 1,
				   colon + strlen(colon), 0, err);
	else
		ret = error_out(err, "'%s' is a relative path; make it "
				"absolute first", address);
	if (ret) {
		git_url_release(&tmp);
		git_url_clear(url);
		return -1;
	}
	return finish(url, &tmp, err);
}

struct segment {
	const char *s;
	size_t len;
};

static int segment_is(const struct segment *seg, const char *str)
{
	return seg->len == strlen(str) && !memcmp(seg->s, str, seg->len);
}

/* Join segments [from, to) with '/'. */
static void join_segments(struct buf *out, const struct segment *segs,
			  size_t from, size_t to)
{
	for (size_t i = from; i < to; i++) {
		if (i > from)
			buf_addch(out, '/');
		buf_add(out, segs[i].s, segs[i].len);
	}
}

/*
 * The length of "refs/heads/" or "refs/tags/" at the start of `s`, which
 * gitiles writes before a branch or tag, or 0.
 */
static size_t ref_prefix(const char *s)
{
	if (!strncmp(s, "refs/heads/", 11))
		return 11;
	if (!strncmp(s, "refs/tags/", 10))
		return 10;
	return 0;
}

/*
 * Split "<rev>/<path>" from a web URL, where <rev> may itself contain
 * '/': the longest of `refs` that matches whole segments is the revision,
 * or else the first segment is.  After "refs/heads/" or "refs/tags/",
 * `refs` match what follows it, or else its next segment does, and the
 * revision keeps the prefix.
 */
static void split_rev_path(const char *s, const char *const *refs,
			   size_t refs_nr, char **rev, char **path)
{
	size_t prefix = ref_prefix(s), best = 0;
	const char *name = s + prefix;

	for (size_t i = 0; i < refs_nr; i++) {
		size_t len = refs[i] ? strlen(refs[i]) : 0;

		if (len > best && !strncmp(name, refs[i], len) &&
		    (!name[len] || name[len] == '/'))
			best = len;
	}
	if (!best)
		best = segment_end(name) - name;
	best += prefix;
	*rev = xmemdupz(s, best);
	*path = s[best] && s[best + 1] ? xstrdup(s + best + 1) : NULL;
}

/* Skip GitHub's column after a line, the C3 of #L10C3, which git: drops. */
static void skip_column(const char **sp, const char *end)
{
	const char *s = *sp;
	unsigned long column;

	if (s < end && *s == 'C') {
		s++;
		if (!parse_line(&s, end, &column))
			*sp = s;
	}
}

/*
 * A web line anchor, #L10, #L10-L20, #L10-20, gitiles' #10, or GitHub's
 * #L10C3-L20C9 with columns, which are dropped.
 */
static void web_anchor(struct git_url *tmp, const char *s)
{
	const char *end = s + strlen(s);
	unsigned long start, stop = 0;

	if (*s == 'L')
		s++;
	if (parse_line(&s, end, &start))
		return;
	skip_column(&s, end);
	if (s < end) {
		if (*s++ != '-')
			return;
		if (s < end && *s == 'L')
			s++;
		if (parse_line(&s, end, &stop))
			return;
		skip_column(&s, end);
		if (s != end || stop < start)
			return;
		if (stop == start)
			stop = 0;
	}
	tmp->line_start = start;
	tmp->line_end = stop;
}

static int is_github(const char *host, size_t len)
{
	return (len == 10 && starts_with_icase(host, "github.com")) ||
		(len == 14 && starts_with_icase(host, "www.github.com"));
}

/*
 * The page a web URL shows, from the segments after the repository:
 * GitHub's and GitLab's commit/, tree/, blob/, raw/, blame/, compare/,
 * tags/ and releases/tag/, and gitiles' + and +log.
 */
static int web_object(struct git_url *tmp, const struct segment *action,
		      const char *rest, const char *const *refs,
		      size_t refs_nr, struct git_url_error *err)
{
	if (segment_is(action, "commit")) {
		if (strchr(rest, '/'))
			return error_out(err, "a commit page names one commit");
		tmp->rev = xstrdup(rest);
	} else if (segment_is(action, "tree") || segment_is(action, "blob") ||
		   segment_is(action, "raw") || segment_is(action, "blame") ||
		   segment_is(action, "+")) {
		split_rev_path(rest, refs, refs_nr, &tmp->rev, &tmp->path);
	} else if (segment_is(action, "compare")) {
		if (!strstr(rest, ".."))
			return error_out(err, "a compare page needs A..B or A...B");
		tmp->rev = xstrdup(rest);
	} else if (segment_is(action, "+log") || segment_is(action, "tags")) {
		tmp->rev = xstrdup(rest);
	} else if (segment_is(action, "releases") && !strncmp(rest, "tag/", 4)) {
		tmp->rev = xstrdup(rest + 4);
	} else {
		return error_out(err, "'%.*s' isn't a page this knows",
				 (int)action->len, action->s);
	}
	if (!*tmp->rev)
		return error_out(err, "the web URL names no object");
	tmp->separator = GIT_URL_SEP_OBJECT;
	return 0;
}

/*
 * A web URL with no separator is a repository, unless a segment after
 * <owner>/<name>, and not the last, names a page on a host this doesn't
 * know: the src/ of Gitea and Bitbucket, or the blob/ and tree/ of GitHub
 * Enterprise and of GitLab without its /-/.  Returns it, or NULL.
 */
static const struct segment *unknown_page(const struct segment *segs,
					  size_t nr)
{
	static const char *const pages[] = {
		"blob", "tree", "raw", "blame", "commit", "commits",
		"compare", "src",
	};

	for (size_t i = 2; i + 1 < nr; i++)
		for (size_t j = 0; j < sizeof(pages) / sizeof(*pages); j++)
			if (segment_is(&segs[i], pages[j]))
				return &segs[i];
	return NULL;
}

int git_url_from_web(struct git_url *url, const char *address,
		     const char *default_branch,
		     const char *const *refs, size_t refs_nr,
		     struct git_url_error *err)
{
	const char *rest, *end, *path_end, *fragment, *slash, *host, *host_end;
	struct buf path, repo, object;	/* strbuf in git */
	struct segment *segs = NULL;
	size_t nr = 0, repo_end = 0, action = 0;
	struct git_url tmp;
	int ret = -1;

	if (!address || (!starts_with_icase(address, "https://") &&
			 !starts_with_icase(address, "http://")))
		return git_url_from_clone(url, address, err);

	git_url_init(&tmp);
	buf_init(&path);
	buf_init(&repo);
	buf_init(&object);
	rest = strstr(address, "://") + 3;
	fragment = strchr(rest, '#');
	end = fragment ? fragment : rest + strlen(rest);
	path_end = (const char *)memchr(rest, '?', end - rest);
	if (!path_end)
		path_end = end;
	slash = (const char *)memchr(rest, '/', path_end - rest);
	if (!slash)
		slash = path_end;
	host_end = find_host(rest, slash, &host);

	if (decode(&path, slash, path_end - slash, is_query_char,
		   "web URL", err))
		goto out;
	segs = (struct segment *)xrealloc(NULL, (path.len + 1) * sizeof(*segs));
	for (const char *p = buf_str(&path); *p; ) {
		const char *e = segment_end(p);

		if (e > p) {
			segs[nr].s = p;
			segs[nr].len = e - p;
			nr++;
		}
		p = *e ? e + 1 : e;
	}

	if (is_github(host, host_end - host)) {
		if (nr > 2) {
			repo_end = 2;
			action = 2;
		}
	} else {
		for (size_t i = 1; i < nr && !repo_end; i++) {
			if (segment_is(&segs[i], "-") && i + 1 < nr) {
				repo_end = i;
				action = i + 1;
			} else if (segment_is(&segs[i], "+") ||
				   segment_is(&segs[i], "+log")) {
				repo_end = i;
				action = i;
			}
		}
	}
	if (!repo_end) {
		/* no object: the repository, as a clone address */
		char *clone;

		if (!is_github(host, host_end - host)) {
			const struct segment *page = unknown_page(segs, nr);

			if (page) {
				error_out(err, "'%.*s' looks like a page on "
					  "a web host this doesn't know",
					  (int)page->len, page->s);
				goto out;
			}
		}
		clone = xmemdupz(address, path_end - address);
		ret = git_url_from_clone(url, clone, err);
		free(clone);
		goto out;
	}

	buf_addch(&repo, '/');
	join_segments(&repo, segs, 0, repo_end);
	trim_repo(&repo, 0);
	join_segments(&object, segs, action + 1, nr);
	if (web_object(&tmp, &segs[action], buf_str(&object), refs, refs_nr,
		       err))
		goto out;
	if (tmp.path && (segment_is(&segs[action], "tree") ||
			 path.buf[path.len - 1] == '/')) {
		/* a folder: a tree page, or a path that ends with '/' */
		char *folder = (char *)xrealloc(tmp.path, strlen(tmp.path) + 2);

		strcat(folder, "/");
		tmp.path = folder;
	}

	tmp.form = GIT_URL_REMOTE;
	tmp.host = xmemdupz(host, host_end - host);
	tmp.repo = buf_detach(&repo);
	if (tmp.path &&
	    (!strcmp(tmp.rev, "HEAD") ||
	     (default_branch &&
	      (!strcmp(tmp.rev, default_branch) ||
	       (!strncmp(tmp.rev, "refs/heads/", 11) &&
		!strcmp(tmp.rev + 11, default_branch)))))) {
		free(tmp.rev);
		tmp.rev = NULL;
		tmp.separator = GIT_URL_SEP_PATH;
	}
	if (tmp.path && !is_folder(tmp.path) && fragment)
		web_anchor(&tmp, fragment + 1);
	ret = finish(url, &tmp, err);
out:
	if (ret)
		git_url_clear(url);
	git_url_release(&tmp);
	buf_release(&path);
	buf_release(&repo);
	buf_release(&object);
	free(segs);
	return ret;
}

/* Converting to web URLs and clone addresses */

static size_t count_segments(const char *repo, size_t len)
{
	size_t nr = 0;

	for (size_t i = 0; i < len; i++)
		if (repo[i] == '/')
			nr++;
	return nr;
}

/*
 * Whether a revision is shown as a commit: 7 to 64 hex digits, unless the
 * clone has a ref with exactly that name.
 */
static int is_commit(const char *rev, const char *const *refs, size_t refs_nr)
{
	if (!is_object_name(rev))
		return 0;
	for (size_t i = 0; i < refs_nr; i++)
		if (refs[i] && !strcmp(refs[i], rev))
			return 0;
	return 1;
}

int git_url_to_web(const struct git_url *url, enum git_url_host host,
		   const char *default_branch,
		   const char *const *refs, size_t refs_nr,
		   char **out, struct git_url_error *err)
{
	struct buf sb;	/* strbuf in git */
	const char *rev = url->rev;
	const char *kind = "blob";
	size_t repo_len, path_len = 0;

	*out = NULL;
	if (check_fields(url, err))
		return -1;
	if (url->form != GIT_URL_REMOTE)
		return error_out(err, "only a git://<host>/ URL has a web page");
	if (host != GIT_URL_HOST_GITHUB && host != GIT_URL_HOST_GITLAB &&
	    host != GIT_URL_HOST_GITILES)
		return error_out(err, "unknown web host %d", (int)host);
	repo_len = strlen(url->repo);
	if (ends_with(url->repo, repo_len, ".git"))
		repo_len -= 4;
	if (host == GIT_URL_HOST_GITHUB &&
	    count_segments(url->repo, repo_len) != 2)
		return error_out(err, "a GitHub repository is <owner>/<name>, "
				 "not '%.*s'", (int)repo_len, url->repo);
	if (url->separator == GIT_URL_SEP_PATH) {
		if (host != GIT_URL_HOST_GITLAB)
			rev = "HEAD";
		else if (default_branch && *default_branch)
			rev = default_branch;
		else
			return error_out(err, "a /+/ path on GitLab needs "
					 "the default branch");
	}
	if (url->range == GIT_URL_RANGE_THREE_DOT &&
	    host == GIT_URL_HOST_GITILES)
		return error_out(err, "gitiles shows A..B, not A...B");

	buf_init(&sb);
	buf_addstr(&sb, "https://");
	buf_addstr(&sb, url->host);
	format_repo(&sb, url->repo, repo_len);

	if (url->path) {
		/*
		 * GitHub and GitLab show a folder on their tree page, and
		 * don't write its trailing '/'; gitiles keeps it.
		 */
		path_len = strlen(url->path);
		if (is_folder(url->path)) {
			kind = "tree";
			if (host != GIT_URL_HOST_GITILES)
				path_len--;
		}
		if (host == GIT_URL_HOST_GITHUB) {
			buf_addch(&sb, '/');
			buf_addstr(&sb, kind);
		} else if (host == GIT_URL_HOST_GITLAB) {
			buf_addstr(&sb, "/-/");
			buf_addstr(&sb, kind);
		} else {
			buf_addstr(&sb, "/+");
		}
		buf_addch(&sb, '/');
		encode(&sb, rev, is_rev_char);
		buf_addch(&sb, '/');
		encode_mem(&sb, url->path, path_len, is_path_char);
	} else if (rev) {
		const char *page;

		if (url->range != GIT_URL_RANGE_NONE)
			page = host == GIT_URL_HOST_GITILES ? "+log" : "compare";
		else if (host == GIT_URL_HOST_GITILES)
			page = "+";
		else
			page = is_commit(rev, refs, refs_nr) ? "commit" : "tree";
		buf_addstr(&sb, host == GIT_URL_HOST_GITLAB ? "/-/" : "/");
		buf_addstr(&sb, page);
		buf_addch(&sb, '/');
		encode(&sb, rev, is_rev_char);
	}

	if (url->path && url->line_start) {
		buf_addstr(&sb, host == GIT_URL_HOST_GITILES ? "#" : "#L");
		buf_addnum(&sb, url->line_start);
		if (url->line_end && host == GIT_URL_HOST_GITHUB) {
			buf_addstr(&sb, "-L");
			buf_addnum(&sb, url->line_end);
		} else if (url->line_end && host == GIT_URL_HOST_GITLAB) {
			buf_addch(&sb, '-');
			buf_addnum(&sb, url->line_end);
		}
	}
	*out = buf_detach(&sb);
	return 0;
}

int git_url_to_clone(const struct git_url *url, char **out,
		     struct git_url_error *err)
{
	struct buf sb;	/* strbuf in git */
	size_t len;

	*out = NULL;
	if (check_fields(url, err))
		return -1;
	if (url->form == GIT_URL_CURRENT)
		return error_out(err, "the current repository has no "
				 "clone address");
	if (url->form == GIT_URL_LOCAL) {
		*out = xstrdup(url->repo);
		return 0;
	}

	/*
	 * https:// for every host, since git:// is unauthenticated and rarely
	 * served; the port, which is git://'s, is dropped.  gitiles
	 * repositories have no ".git".
	 */
	buf_init(&sb);
	len = strlen(url->repo);
	buf_addstr(&sb, "https://");
	buf_addstr(&sb, url->host);
	format_repo(&sb, url->repo, len);
	if (!ends_with(url->repo, len, ".git") &&
	    !ends_with(url->host, strlen(url->host), ".googlesource.com"))
		buf_addstr(&sb, ".git");
	*out = buf_detach(&sb);
	return 0;
}

/* Qualifying a URL in the current form */

static char *dup_or_null(const char *str)
{
	return str ? xstrdup(str) : NULL;
}

/* Copy everything `src` has into `dst`, which must be initialised. */
static void copy_url(struct git_url *dst, const struct git_url *src)
{
	git_url_clear(dst);
	dst->form = src->form;
	dst->separator = src->separator;
	dst->range = src->range;
	dst->host = dup_or_null(src->host);
	dst->repo = dup_or_null(src->repo);
	dst->rev = dup_or_null(src->rev);
	dst->path = dup_or_null(src->path);
	dst->port = src->port;
	dst->line_start = src->line_start;
	dst->line_end = src->line_end;
	for (size_t i = 0; i < src->params_nr; i++)
		add_param(dst, xstrdup(src->params[i].name),
			  xstrdup(src->params[i].value ? src->params[i].value
				  : ""));
}

int git_url_qualify(struct git_url *out, const struct git_url *url,
		    const struct git_url *repo, struct git_url_error *err)
{
	struct git_url tmp;

	if (check_fields(repo, err))
		goto fail;
	if (repo->form == GIT_URL_CURRENT) {
		error_out(err, "the repository to qualify a URL with must be "
			  "named by a local path or a host");
		goto fail;
	}

	git_url_init(&tmp);
	copy_url(&tmp, url);
	if (tmp.form == GIT_URL_CURRENT) {
		tmp.form = repo->form;
		tmp.host = dup_or_null(repo->host);
		tmp.repo = xstrdup(repo->repo);
		tmp.port = repo->port;
	}
	/* finish() checks the result, as parsing it would */
	return finish(out, &tmp, err);
fail:
	if (out != url && out != repo)
		git_url_clear(out);
	return -1;
}

/* Short forms, to show in prose */

/* Append the `len` bytes of `rev`, cut to `abbrev` digits if a full SHA. */
static void add_abbreviated(struct buf *sb, const char *rev, size_t len,
			    size_t abbrev)
{
	if (len == 40 || len == 64) {
		size_t i = 0;

		while (i < len && hex_value((unsigned char)rev[i]) >= 0)
			i++;
		if (i == len && abbrev < len)
			len = abbrev;
	}
	buf_add(sb, rev, len);
}

int git_url_abbreviate(const struct git_url *url, size_t abbrev, char **out,
		       struct git_url_error *err)
{
	struct git_url tmp;
	int ret;

	*out = NULL;
	if (check_fields(url, err))
		return -1;
	if (url->separator == GIT_URL_SEP_NONE)
		return git_url_format(url, out, err);
	if (!abbrev)
		abbrev = HEX_SZ_MIN;

	git_url_init(&tmp);
	tmp.separator = url->separator;
	tmp.range = url->range;
	tmp.path = dup_or_null(url->path);
	tmp.line_start = url->line_start;
	tmp.line_end = url->line_end;
	if (url->rev) {
		struct buf rev;	/* strbuf in git */
		const char *dots = strstr(url->rev, "..");

		buf_init(&rev);
		if (dots) {
			size_t n = dots[2] == '.' ? 3 : 2;

			add_abbreviated(&rev, url->rev, dots - url->rev, abbrev);
			buf_add(&rev, dots, n);
			add_abbreviated(&rev, dots + n, strlen(dots + n), abbrev);
		} else {
			add_abbreviated(&rev, url->rev, strlen(url->rev), abbrev);
		}
		tmp.rev = buf_detach(&rev);
	}
	ret = git_url_format(&tmp, out, err);
	git_url_release(&tmp);
	return ret;
}

/* Finding git: URLs in prose */

/*
 * What can't come just before "git:" for it to start a URL: a character
 * that would make it the end of a longer word or of another URL.  '_' and
 * '*' can, as Markdown's emphasis; bytes past ASCII can too, so a URL in
 * curly quotes is found.
 */
static int joins_word(int c)
{
	return is_alpha(c) || is_digit(c) || (c && strchr("-./+:%@~=&?#$", c));
}

/* What a URL can have, so what goes on a match until it doesn't. */
static int in_url(int c)
{
	return is_unreserved(c) || is_sub_delim(c) ||
		(c && strchr(":/?#@%", c));
}

static size_t count_char(const char *s, size_t len, int c)
{
	size_t n = 0;

	for (size_t i = 0; i < len; i++)
		n += s[i] == c;
	return n;
}

/*
 * Where the revision starts in the `len` bytes at `s`, which start with
 * "git:": after "git:" in the current form, unless "+/" follows it, and
 * after the first "/-/" in the local and remote forms, unless "/+/" comes
 * first.  Returns 0 when there is no revision.
 */
static size_t rev_offset(const char *s, size_t len)
{
	size_t i;

	if (len < 6 || memcmp(s + 4, "//", 2))
		return len >= 6 && !memcmp(s + 4, "+/", 2) ? 0 : 4;
	i = 6;
	while (i < len && s[i] != '/')
		i++;
	for (; i + 3 <= len; i++) {
		if (!memcmp(s + i, "/-/", 3))
			return i + 3;
		if (!memcmp(s + i, "/+/", 3))
			return 0;
	}
	return 0;
}

/*
 * Where a prose range's second "git:" is in the `len` bytes at `s`: one
 * after ".." or "..." in the revision, before the ':' of a path, '?' or
 * '#'.  Returns its offset, or 0 when there is none.
 */
static size_t prose_join(const char *s, size_t len)
{
	size_t i = rev_offset(s, len);

	if (!i)
		return 0;
	for (; i + 6 <= len; i++) {
		if (s[i] == ':' || s[i] == '?' || s[i] == '#')
			break;
		if (!memcmp(s + i, "..", 2) &&
		    starts_with_icase(s + i + 2, "git:"))
			return i + 2;
	}
	return 0;
}

/*
 * The end of the URL starting at `s`, before trailing punctuation: a
 * "git:" after ".." anywhere but where prose_join() finds it ends it.
 */
static size_t url_extent(const char *s, size_t len, int emphasis)
{
	size_t end = 4, join;	/* past "git:" */

	/* an IPv6 host, git://[::1]/…, is the only place for '[' and ']' */
	if (len > 7 && !memcmp(s + 4, "//[", 3)) {
		const char *close = (const char *)memchr(s + 7, ']', len - 7);

		if (close)
			end = close - s + 1;
	}
	while (end < len && in_url((unsigned char)s[end]))
		end++;

	join = prose_join(s, end);
	for (size_t i = 4; i + 6 <= end; i++) {
		if (!memcmp(s + i, "..", 2) && i + 2 != join &&
		    starts_with_icase(s + i + 2, "git:")) {
			end = i + 2;
			break;
		}
	}

	while (end > 4) {
		int c = s[end - 1];

		if (end > 6 && c == 's' && s[end - 2] == '\'') {
			/* a possessive, git:main's */
			end -= 2;
		} else if (strchr(".,;:!?'*", c) || (c == '_' && emphasis) ||
			   (c == ')' && count_char(s, end, '(') <
					count_char(s, end, ')'))) {
			end--;
		} else {
			break;
		}
	}
	return end;
}

/*
 * Parse the `len` bytes at `s` as a git: URL, with a prose range's second
 * "git:", in "..git:" or "...git:" in the revision, dropped.
 */
static int parse_prose(struct git_url *url, const char *s, size_t len)
{
	struct buf sb;	/* strbuf in git */
	size_t join = prose_join(s, len);
	int ret;

	buf_init(&sb);
	buf_add(&sb, s, len);
	if (join) {
		memmove(sb.buf + join, sb.buf + join + 4,
			sb.len - (join + 4) + 1);
		sb.len -= 4;
	}
	ret = git_url_parse(url, buf_str(&sb), NULL);
	buf_release(&sb);
	return ret;
}

int git_url_find(const char *text, size_t len, size_t *start, size_t *end,
		 struct git_url *url)
{
	for (size_t i = 0; i + 4 < len; i++) {
		size_t extent;
		int before = i ? (unsigned char)text[i - 1] : 0;

		if (memchr(text + i, '\0', 4) ||
		    !starts_with_icase(text + i, "git:") || joins_word(before))
			continue;
		extent = url_extent(text + i, len - i, before == '_');
		if (!parse_prose(url, text + i, extent)) {
			*start = i;
			*end = i + extent;
			return 1;
		}
	}
	git_url_clear(url);
	return 0;
}
