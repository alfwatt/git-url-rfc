/*
 * test-git-url: run the git: URL library from the command line, as git's
 * t/helper/test-tool runs its parts.  `make test` runs it over Fixtures/.
 *
 *   test-git-url parse <url>
 *   test-git-url format <url>
 *   test-git-url from [--head=<branch>] <clone-or-web-url> [<ref>...]
 *   test-git-url to [--head=<branch>] github|gitlab|gitiles|clone <url>
 *                [<ref>...]
 *   test-git-url qualify <repository-url> <url>
 *   test-git-url find <text>
 *   test-git-url abbreviate [--abbrev=<n>] <url>
 *   test-git-url run-fixtures <dir>
 *
 * `parse` prints one "field: value" line for each part the URL has, in
 * this order, and leaves out the parts it doesn't have:
 *
 *   form: current|local|remote      always
 *   host: <host>                    lowercased; IPv6 keeps its brackets
 *   port: <port>
 *   repository: <path>              decoded, e.g. /odd/+/repo
 *   separator: object|path          implied in the current form
 *   rev: <revision>                 decoded; a range is A..B or A...B
 *   range: ..|...
 *   path: <path>                    decoded
 *   query.<name>: <value>           one line per hint, in order, decoded
 *   lines: L<n>[-L<m>]
 *
 * `from` takes a web URL, or else a clone address.  `--head` names the
 * remote's default branch, so a file or folder on it becomes a /+/ path;
 * the refs, the clone's short ref names, settle where a branch with '/'
 * in it ends.  `to` prints a web URL or a clone address; `--head` is the
 * branch a /+/ path names on GitLab, and the refs say whether a revision
 * of hex digits is a ref rather than a commit.
 *
 * `qualify` prints <url> in the repository <repository-url> names.  `find`
 * prints each git: URL in <text>, one line each: its byte offsets as
 * <start>-<end>, the text it matched, and the URL, tab-separated.
 * `abbreviate` prints the short form of <url>, to show as a link's text.
 *
 * `run-fixtures` checks <dir>/parse.tsv, convert.tsv, invalid.tsv,
 * qualify.tsv, find.tsv and abbreviate.tsv, whose
 * columns their header comments describe, and that every URL in
 * <dir>/examples.uri is in them.  It prints each failure and a count, and
 * exits 1 if any failed.
 */

#include "git-url.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_LINE 8192
#define MAX_FIELDS 16

static const char *usage_text =
	"usage: test-git-url parse <url>\n"
	"   or: test-git-url format <url>\n"
	"   or: test-git-url from [--head=<branch>] <clone-or-web-url> [<ref>...]\n"
	"   or: test-git-url to [--head=<branch>] github|gitlab|gitiles|clone <url> [<ref>...]\n"
	"   or: test-git-url qualify <repository-url> <url>\n"
	"   or: test-git-url find <text>\n"
	"   or: test-git-url abbreviate [--abbrev=<n>] <url>\n"
	"   or: test-git-url run-fixtures <dir>\n";

static int usage(void)
{
	fputs(usage_text, stderr);
	return 129;
}

static int report(struct git_url_error *err)
{
	fprintf(stderr, "error: %s\n", err->message ? err->message : "unknown");
	git_url_error_release(err);
	return 1;
}

static const char *form_name(enum git_url_form form)
{
	switch (form) {
	case GIT_URL_CURRENT:
		return "current";
	case GIT_URL_LOCAL:
		return "local";
	case GIT_URL_REMOTE:
		return "remote";
	}
	return "?";
}

static const char *separator_name(enum git_url_separator separator)
{
	switch (separator) {
	case GIT_URL_SEP_NONE:
		return "";
	case GIT_URL_SEP_OBJECT:
		return "object";
	case GIT_URL_SEP_PATH:
		return "path";
	}
	return "?";
}

static const char *range_name(enum git_url_range range)
{
	switch (range) {
	case GIT_URL_RANGE_NONE:
		return "";
	case GIT_URL_RANGE_TWO_DOT:
		return "..";
	case GIT_URL_RANGE_THREE_DOT:
		return "...";
	}
	return "?";
}

static void format_lines(const struct git_url *url, char *out, size_t size)
{
	if (!url->line_start)
		*out = '\0';
	else if (!url->line_end)
		snprintf(out, size, "L%lu", url->line_start);
	else
		snprintf(out, size, "L%lu-L%lu", url->line_start, url->line_end);
}

static void print_field(const char *name, const char *value)
{
	if (value && *value)
		printf("%s: %s\n", name, value);
}

static int cmd_parse(int argc, const char **argv)
{
	struct git_url url;
	struct git_url_error err;
	char port[16], lines[48];

	if (argc != 1)
		return usage();
	git_url_init(&url);
	git_url_error_init(&err);
	if (git_url_parse(&url, argv[0], &err))
		return report(&err);

	snprintf(port, sizeof(port), "%u", url.port);
	format_lines(&url, lines, sizeof(lines));
	print_field("form", form_name(url.form));
	print_field("host", url.host);
	print_field("port", url.port ? port : NULL);
	print_field("repository", url.repo);
	print_field("separator", separator_name(url.separator));
	print_field("rev", url.rev);
	print_field("range", range_name(url.range));
	print_field("path", url.path);
	for (size_t i = 0; i < url.params_nr; i++)
		printf("query.%s:%s%s\n", url.params[i].name,
		       *url.params[i].value ? " " : "", url.params[i].value);
	print_field("lines", lines);
	git_url_release(&url);
	return 0;
}

static int cmd_format(int argc, const char **argv)
{
	struct git_url url;
	struct git_url_error err;
	char *out;

	if (argc != 1)
		return usage();
	git_url_init(&url);
	git_url_error_init(&err);
	if (git_url_parse(&url, argv[0], &err) ||
	    git_url_format(&url, &out, &err)) {
		git_url_release(&url);
		return report(&err);
	}
	puts(out);
	free(out);
	git_url_release(&url);
	return 0;
}

static int cmd_from(int argc, const char **argv)
{
	struct git_url url;
	struct git_url_error err;
	const char *head = NULL;
	char *out;

	if (argc && !strncmp(argv[0], "--head=", 7)) {
		head = argv[0] + 7;
		argc--;
		argv++;
	}
	if (argc < 1)
		return usage();
	git_url_init(&url);
	git_url_error_init(&err);
	if (git_url_from_web(&url, argv[0], head, argv + 1, argc - 1, &err) ||
	    git_url_format(&url, &out, &err)) {
		git_url_release(&url);
		return report(&err);
	}
	puts(out);
	free(out);
	git_url_release(&url);
	return 0;
}

static int host_from_name(const char *name, enum git_url_host *host)
{
	if (!strcmp(name, "github"))
		*host = GIT_URL_HOST_GITHUB;
	else if (!strcmp(name, "gitlab"))
		*host = GIT_URL_HOST_GITLAB;
	else if (!strcmp(name, "gitiles"))
		*host = GIT_URL_HOST_GITILES;
	else
		return -1;
	return 0;
}

/* `to`, for the command line and the fixtures: "clone" or a web host. */
static int convert_to(const char *host_name, const char *str,
		      const char *default_branch,
		      const char *const *refs, size_t refs_nr,
		      char **out, struct git_url_error *err)
{
	struct git_url url;
	enum git_url_host host;
	int ret;

	git_url_init(&url);
	if (git_url_parse(&url, str, err))
		return -1;
	if (!strcmp(host_name, "clone"))
		ret = git_url_to_clone(&url, out, err);
	else if (host_from_name(host_name, &host))
		ret = -1;
	else
		ret = git_url_to_web(&url, host, default_branch,
				     refs, refs_nr, out, err);
	git_url_release(&url);
	return ret;
}

static int cmd_to(int argc, const char **argv)
{
	struct git_url_error err;
	enum git_url_host host;
	const char *head = NULL;
	char *out;

	if (argc && !strncmp(argv[0], "--head=", 7)) {
		head = argv[0] + 7;
		argc--;
		argv++;
	}
	if (argc < 2 ||
	    (strcmp(argv[0], "clone") && host_from_name(argv[0], &host)))
		return usage();
	git_url_error_init(&err);
	if (convert_to(argv[0], argv[1], head, argv + 2, argc - 2, &out, &err))
		return report(&err);
	puts(out);
	free(out);
	return 0;
}


static int cmd_abbreviate(int argc, const char **argv)
{
	struct git_url url;
	struct git_url_error err;
	size_t abbrev = 0;
	char *out = NULL;
	int ret = 0;

	if (argc && !strncmp(argv[0], "--abbrev=", 9)) {
		abbrev = (size_t)strtoul(argv[0] + 9, NULL, 10);
		argc--;
		argv++;
	}
	if (argc != 1)
		return usage();
	git_url_init(&url);
	git_url_error_init(&err);
	if (git_url_parse(&url, argv[0], &err) ||
	    git_url_abbreviate(&url, abbrev, &out, &err))
		ret = report(&err);
	else
		puts(out);
	free(out);
	git_url_release(&url);
	return ret;
}

static int cmd_qualify(int argc, const char **argv)
{
	struct git_url url, repo;
	struct git_url_error err;
	char *out = NULL;
	int ret = 0;

	if (argc != 2)
		return usage();
	git_url_init(&url);
	git_url_init(&repo);
	git_url_error_init(&err);
	if (git_url_parse(&repo, argv[0], &err) ||
	    git_url_parse(&url, argv[1], &err) ||
	    git_url_qualify(&url, &url, &repo, &err) ||
	    git_url_format(&url, &out, &err))
		ret = report(&err);
	else
		puts(out);
	free(out);
	git_url_release(&url);
	git_url_release(&repo);
	return ret;
}

/* Each git: URL in `text`: its offsets, the text matched, and the URL. */
static int cmd_find(int argc, const char **argv)
{
	struct git_url url;
	struct git_url_error err;
	const char *text;
	size_t len, pos = 0, start, end;

	if (argc != 1)
		return usage();
	text = argv[0];
	len = strlen(text);
	git_url_init(&url);
	git_url_error_init(&err);
	while (git_url_find(text + pos, len - pos, &start, &end, &url)) {
		char *out;

		if (git_url_format(&url, &out, &err)) {
			git_url_release(&url);
			return report(&err);
		}
		printf("%lu-%lu\t%.*s\t%s\n", (unsigned long)(pos + start),
		       (unsigned long)(pos + end), (int)(end - start),
		       text + pos + start, out);
		free(out);
		pos += end;
	}
	git_url_release(&url);
	return 0;
}

/* The fixture runner */

struct list {
	char **items;
	size_t nr;
	size_t alloc;
};

static void list_add(struct list *list, const char *str)
{
	if (list->nr == list->alloc) {
		list->alloc = list->alloc ? list->alloc * 2 : 64;
		list->items = (char **)realloc(list->items,
				list->alloc * sizeof(*list->items));
		if (!list->items)
			abort();
	}
	list->items[list->nr] = (char *)malloc(strlen(str) + 1);
	if (!list->items[list->nr])
		abort();
	strcpy(list->items[list->nr++], str);
}

static int list_has(const struct list *list, const char *str)
{
	for (size_t i = 0; i < list->nr; i++)
		if (!strcmp(list->items[i], str))
			return 1;
	return 0;
}

static void list_release(struct list *list)
{
	for (size_t i = 0; i < list->nr; i++)
		free(list->items[i]);
	free(list->items);
}

struct fixtures {
	const char *dir;
	int passed;
	int failed;
	struct list parse_urls;		/* parse.tsv's url column */
	struct list convert_urls;	/* convert.tsv's git column */
	struct list addresses;		/* convert.tsv's address column */
};

/* One TSV file, read a row at a time. */
struct tsv {
	FILE *fp;
	char path[1024];
	char line[MAX_LINE];
	int line_nr;
	char *fields[MAX_FIELDS];
	int nr;
};

static void chomp(char *line)
{
	size_t len = strlen(line);

	while (len && (line[len - 1] == '\n' || line[len - 1] == '\r'))
		line[--len] = '\0';
}

/*
 * Read the next row that isn't blank or a "#" comment into tsv->fields,
 * padded with "" to `columns` fields.  Returns 1 for a row, 0 at the end,
 * and -1 for a row with too many fields or a line that is too long.
 */
static int tsv_next(struct tsv *tsv, int columns)
{
	char *p;

	while (fgets(tsv->line, sizeof(tsv->line), tsv->fp)) {
		tsv->line_nr++;
		if (!strchr(tsv->line, '\n') && !feof(tsv->fp)) {
			fprintf(stderr, "%s:%d: line too long\n",
				tsv->path, tsv->line_nr);
			return -1;
		}
		chomp(tsv->line);
		if (!*tsv->line || *tsv->line == '#')
			continue;
		tsv->nr = 0;
		for (p = tsv->line; ; ) {
			char *tab = strchr(p, '\t');

			if (tsv->nr == columns) {
				fprintf(stderr, "%s:%d: more than %d fields\n",
					tsv->path, tsv->line_nr, columns);
				return -1;
			}
			tsv->fields[tsv->nr++] = p;
			if (!tab)
				break;
			*tab = '\0';
			p = tab + 1;
		}
		while (tsv->nr < columns)
			tsv->fields[tsv->nr++] = (char *)"";
		return 1;
	}
	return 0;
}

/* Open <dir>/<name> and check that its first row is `header`. */
static int tsv_open(struct tsv *tsv, const char *dir, const char *name,
		    const char *header)
{
	int columns = 1;

	for (const char *p = header; *p; p++)
		if (*p == '\t')
			columns++;
	snprintf(tsv->path, sizeof(tsv->path), "%s/%s", dir, name);
	tsv->line_nr = 0;
	tsv->fp = fopen(tsv->path, "r");
	if (!tsv->fp) {
		perror(tsv->path);
		return -1;
	}
	if (tsv_next(tsv, columns) != 1) {
		fprintf(stderr, "%s: no header\n", tsv->path);
		fclose(tsv->fp);
		return -1;
	}
	for (int i = 0; i < tsv->nr; i++) {
		size_t len = strlen(tsv->fields[i]);

		if (strncmp(header, tsv->fields[i], len) ||
		    (header[len] != '\t' && header[len] != '\0')) {
			fprintf(stderr, "%s:%d: header must be: %s\n",
				tsv->path, tsv->line_nr, header);
			fclose(tsv->fp);
			return -1;
		}
		header += len + (header[len] == '\t');
	}
	return columns;
}

static void fail(struct fixtures *fx, struct tsv *tsv, const char *what,
		 const char *subject, const char *got, const char *want)
{
	fx->failed++;
	printf("FAIL %s:%d: %s: %s\n     got:  %s\n     want: %s\n",
	       tsv->path, tsv->line_nr, subject, what,
	       got ? got : "(no message)", want);
}

/* The query part of a printed git: URL, without '?' or the fragment. */
static void query_of(const char *str, char *out, size_t size)
{
	const char *q = strchr(str, '?');
	size_t len;

	*out = '\0';
	if (!q)
		return;
	q++;
	len = strcspn(q, "#");
	if (len >= size)
		len = size - 1;
	memcpy(out, q, len);
	out[len] = '\0';
}

/*
 * parse.tsv: each url parses into these parts, and prints as `normal`
 * ("=" when that is the url itself), which also prints as itself.
 */
static void run_parse(struct fixtures *fx)
{
	static const char *header = "url\tform\thost\tport\trepository\t"
		"separator\trev\trange\tpath\tquery\tlines\tnormal";
	static const char *names[] = {
		"url", "form", "host", "port", "repository", "separator",
		"rev", "range", "path", "query", "lines", "normal"
	};
	struct tsv tsv;
	int columns = tsv_open(&tsv, fx->dir, "parse.tsv", header);
	int row;

	if (columns < 0) {
		fx->failed++;
		return;
	}
	while ((row = tsv_next(&tsv, columns)) == 1) {
		struct git_url url, again;
		struct git_url_error err;
		char port[16], lines[48], query[MAX_LINE];
		char *out = NULL, *out_again = NULL;
		const char *got[12], *want;
		int failed = fx->failed;

		list_add(&fx->parse_urls, tsv.fields[0]);
		git_url_init(&url);
		git_url_init(&again);
		git_url_error_init(&err);
		if (git_url_parse(&url, tsv.fields[0], &err) ||
		    git_url_format(&url, &out, &err)) {
			fail(fx, &tsv, "parse", tsv.fields[0], err.message, "ok");
			git_url_error_release(&err);
			git_url_release(&url);
			continue;
		}
		snprintf(port, sizeof(port), "%u", url.port);
		format_lines(&url, lines, sizeof(lines));
		query_of(out, query, sizeof(query));
		got[0] = tsv.fields[0];
		got[1] = form_name(url.form);
		got[2] = url.host ? url.host : "";
		got[3] = url.port ? port : "";
		got[4] = url.repo ? url.repo : "";
		got[5] = separator_name(url.separator);
		got[6] = url.rev ? url.rev : "";
		got[7] = range_name(url.range);
		got[8] = url.path ? url.path : "";
		got[9] = query;
		got[10] = lines;
		got[11] = out;
		for (int i = 1; i < columns; i++) {
			want = tsv.fields[i];
			if (i == 11 && !strcmp(want, "="))
				want = tsv.fields[0];
			if (strcmp(got[i], want))
				fail(fx, &tsv, names[i], tsv.fields[0],
				     got[i], want);
		}
		if (git_url_parse(&again, out, &err) ||
		    git_url_format(&again, &out_again, &err))
			fail(fx, &tsv, "normal form parses", out, err.message, "ok");
		else if (strcmp(out, out_again))
			fail(fx, &tsv, "normal form is stable", out, out_again, out);
		if (fx->failed == failed)
			fx->passed++;
		free(out);
		free(out_again);
		git_url_error_release(&err);
		git_url_release(&url);
		git_url_release(&again);
	}
	if (row < 0)
		fx->failed++;
	fclose(tsv.fp);
}

/*
 * convert.tsv: `git` converts to `address` on `host` (way ">"), `address`
 * converts back to `git` ("<"), or both ("=").
 */
static void run_convert(struct fixtures *fx)
{
	static const char *header = "git\tway\thost\taddress\thead\trefs";
	struct tsv tsv;
	int columns = tsv_open(&tsv, fx->dir, "convert.tsv", header);
	int row;

	if (columns < 0) {
		fx->failed++;
		return;
	}
	while ((row = tsv_next(&tsv, columns)) == 1) {
		const char *git = tsv.fields[0], *way = tsv.fields[1];
		const char *host = tsv.fields[2], *address = tsv.fields[3];
		const char *head = *tsv.fields[4] ? tsv.fields[4] : NULL;
		const char *refs[MAX_FIELDS];
		size_t refs_nr = 0;
		struct git_url_error err;
		enum git_url_host web;
		int failed = fx->failed;
		char *out = NULL;

		list_add(&fx->convert_urls, git);
		list_add(&fx->addresses, address);
		for (char *p = strtok(tsv.fields[5], " "); p && refs_nr < MAX_FIELDS;
		     p = strtok(NULL, " "))
			refs[refs_nr++] = p;
		git_url_error_init(&err);
		if ((strcmp(host, "clone") && host_from_name(host, &web)) ||
		    (strcmp(way, "=") && strcmp(way, ">") && strcmp(way, "<"))) {
			fail(fx, &tsv, "host and way", git, host, "clone|github|gitlab|gitiles, =|>|<");
			continue;
		}

		if (strcmp(way, "<")) {
			if (convert_to(host, git, head, refs, refs_nr,
				       &out, &err))
				fail(fx, &tsv, host, git, err.message, address);
			else if (strcmp(out, address))
				fail(fx, &tsv, host, git, out, address);
			free(out);
			out = NULL;
		}
		if (strcmp(way, ">")) {
			struct git_url url;
			int ret;

			git_url_init(&url);
			if (!strcmp(host, "clone"))
				ret = git_url_from_clone(&url, address, &err);
			else
				ret = git_url_from_web(&url, address, head,
						       refs, refs_nr, &err);
			if (ret || git_url_format(&url, &out, &err))
				fail(fx, &tsv, "git", address, err.message, git);
			else if (strcmp(out, git))
				fail(fx, &tsv, "git", address, out, git);
			free(out);
			git_url_release(&url);
		}
		if (fx->failed == failed)
			fx->passed++;
		git_url_error_release(&err);
	}
	if (row < 0)
		fx->failed++;
	fclose(tsv.fp);
}

/*
 * invalid.tsv: `op` on `input` fails with exactly `error`.  The op is
 * parse, from (a web URL or clone address), or to-<host> (a git: URL
 * that parses but doesn't convert).
 */
static void run_invalid(struct fixtures *fx)
{
	static const char *header = "op\tinput\terror";
	struct tsv tsv;
	int columns = tsv_open(&tsv, fx->dir, "invalid.tsv", header);
	int row;

	if (columns < 0) {
		fx->failed++;
		return;
	}
	while ((row = tsv_next(&tsv, columns)) == 1) {
		const char *op = tsv.fields[0], *input = tsv.fields[1];
		const char *want = tsv.fields[2];
		struct git_url url;
		struct git_url_error err;
		char *out = NULL;
		int ret;

		git_url_init(&url);
		git_url_error_init(&err);
		if (!strcmp(op, "parse")) {
			ret = git_url_parse(&url, input, &err);
		} else if (!strcmp(op, "from")) {
			ret = git_url_from_web(&url, input, NULL, NULL, 0,
					       &err);
		} else if (!strncmp(op, "to-", 3)) {
			ret = convert_to(op + 3, input, NULL, NULL, 0,
					 &out, &err);
		} else {
			fail(fx, &tsv, "op", input, op, "parse|from|to-<host>");
			continue;
		}
		if (!ret)
			fail(fx, &tsv, op, input, out ? out : "accepted", want);
		else if (!err.message || strcmp(err.message, want))
			fail(fx, &tsv, op, input,
			     err.message ? err.message : "(no message)", want);
		else
			fx->passed++;
		free(out);
		git_url_error_release(&err);
		git_url_release(&url);
	}
	if (row < 0)
		fx->failed++;
	fclose(tsv.fp);
}
/* abbreviate.tsv: `url`'s short form, with `abbrev` digits, is `short`. */
static void run_abbreviate(struct fixtures *fx)
{
	static const char *header = "url\tabbrev\tshort";
	struct tsv tsv;
	int columns = tsv_open(&tsv, fx->dir, "abbreviate.tsv", header);
	int row;

	if (columns < 0) {
		fx->failed++;
		return;
	}
	while ((row = tsv_next(&tsv, columns)) == 1) {
		struct git_url url;
		struct git_url_error err;
		size_t abbrev = (size_t)strtoul(tsv.fields[1], NULL, 10);
		char *out = NULL;

		git_url_init(&url);
		git_url_error_init(&err);
		if (git_url_parse(&url, tsv.fields[0], &err) ||
		    git_url_abbreviate(&url, abbrev, &out, &err))
			fail(fx, &tsv, "abbreviate", tsv.fields[0], err.message,
			     tsv.fields[2]);
		else if (strcmp(out, tsv.fields[2]))
			fail(fx, &tsv, "abbreviate", tsv.fields[0], out,
			     tsv.fields[2]);
		else
			fx->passed++;
		free(out);
		git_url_error_release(&err);
		git_url_release(&url);
	}
	if (row < 0)
		fx->failed++;
	fclose(tsv.fp);
}

/*
 * qualify.tsv: `url` qualified by `repository` prints as `qualified`, or
 * fails with the message after "error: ".
 */
static void run_qualify(struct fixtures *fx)
{
	static const char *header = "url\trepository\tqualified";
	struct tsv tsv;
	int columns = tsv_open(&tsv, fx->dir, "qualify.tsv", header);
	int row;

	if (columns < 0) {
		fx->failed++;
		return;
	}
	while ((row = tsv_next(&tsv, columns)) == 1) {
		const char *want = tsv.fields[2];
		struct git_url url, repo, out;
		struct git_url_error err;
		char *str = NULL;
		const char *got;

		git_url_init(&url);
		git_url_init(&repo);
		git_url_init(&out);
		git_url_error_init(&err);
		if (git_url_parse(&url, tsv.fields[0], &err) ||
		    git_url_parse(&repo, tsv.fields[1], &err)) {
			fail(fx, &tsv, "parse", tsv.fields[0], err.message, "ok");
		} else {
			if (git_url_qualify(&out, &url, &repo, &err) ||
			    git_url_format(&out, &str, &err))
				got = NULL;
			else
				got = str;
			if (!strncmp(want, "error: ", 7)) {
				if (got)
					fail(fx, &tsv, "qualify", tsv.fields[0], got, want);
				else if (!err.message || strcmp(err.message, want + 7))
					fail(fx, &tsv, "qualify", tsv.fields[0],
					     err.message, want + 7);
				else
					fx->passed++;
			} else if (!got) {
				fail(fx, &tsv, "qualify", tsv.fields[0], err.message, want);
			} else if (strcmp(got, want)) {
				fail(fx, &tsv, "qualify", tsv.fields[0], got, want);
			} else {
				fx->passed++;
			}
		}
		free(str);
		git_url_error_release(&err);
		git_url_release(&url);
		git_url_release(&repo);
		git_url_release(&out);
	}
	if (row < 0)
		fx->failed++;
	fclose(tsv.fp);
}

/* Append `str` to `list`, a " | "-separated list in `size` bytes. */
static void join_add(char *list, size_t size, const char *str, size_t len)
{
	size_t used = strlen(list);

	snprintf(list + used, size - used, "%s%.*s", used ? " | " : "",
		 (int)len, str);
}

/* find.tsv: each match git_url_find() makes in `text`, in order. */
static void run_find(struct fixtures *fx)
{
	static const char *header = "text\tmatches\turls";
	struct tsv tsv;
	int columns = tsv_open(&tsv, fx->dir, "find.tsv", header);
	int row;

	if (columns < 0) {
		fx->failed++;
		return;
	}
	while ((row = tsv_next(&tsv, columns)) == 1) {
		const char *text = tsv.fields[0];
		size_t len = strlen(text), pos = 0, start, end;
		char matches[MAX_LINE] = "", urls[MAX_LINE] = "";
		struct git_url url;
		struct git_url_error err;
		int failed = fx->failed;

		git_url_init(&url);
		git_url_error_init(&err);
		while (git_url_find(text + pos, len - pos, &start, &end, &url)) {
			char *out;

			join_add(matches, sizeof(matches), text + pos + start,
				 end - start);
			if (git_url_format(&url, &out, &err)) {
				join_add(urls, sizeof(urls), "(unprintable)", 13);
			} else {
				join_add(urls, sizeof(urls), out, strlen(out));
				free(out);
			}
			pos += end;
		}
		if (strcmp(matches, tsv.fields[1]))
			fail(fx, &tsv, "matches", text, matches, tsv.fields[1]);
		if (strcmp(urls, tsv.fields[2]))
			fail(fx, &tsv, "urls", text, urls, tsv.fields[2]);
		if (fx->failed == failed)
			fx->passed++;
		git_url_error_release(&err);
		git_url_release(&url);
	}
	if (row < 0)
		fx->failed++;
	fclose(tsv.fp);
}

/*
 * examples.uri: every git: URL is in parse.tsv, and every URL in the
 * Conversions section is in convert.tsv, so the fixtures cover every
 * example.
 */
static void run_examples(struct fixtures *fx)
{
	struct tsv tsv;
	int conversions = 0;

	snprintf(tsv.path, sizeof(tsv.path), "%s/examples.uri", fx->dir);
	tsv.line_nr = 0;
	tsv.fp = fopen(tsv.path, "r");
	if (!tsv.fp) {
		perror(tsv.path);
		fx->failed++;
		return;
	}
	while (fgets(tsv.line, sizeof(tsv.line), tsv.fp)) {
		const char *uri = tsv.line;
		int failed = fx->failed;

		tsv.line_nr++;
		chomp(tsv.line);
		if (*uri == '#') {
			if (strstr(uri, "---- Conversions ----"))
				conversions = 1;
			continue;
		}
		if (!*uri)
			continue;
		if (!strncmp(uri, "git:", 4)) {
			if (!list_has(&fx->parse_urls, uri))
				fail(fx, &tsv, "in parse.tsv", uri, "missing", "a row");
			if (conversions && !list_has(&fx->convert_urls, uri))
				fail(fx, &tsv, "in convert.tsv", uri, "missing", "a row");
		} else if (!list_has(&fx->addresses, uri)) {
			fail(fx, &tsv, "in convert.tsv", uri, "missing", "a row");
		}
		if (fx->failed == failed)
			fx->passed++;
	}
	fclose(tsv.fp);
}

static int cmd_run_fixtures(int argc, const char **argv)
{
	struct fixtures fx;
	int total = 0;

	if (argc != 1)
		return usage();
	memset(&fx, 0, sizeof(fx));
	fx.dir = argv[0];

	run_parse(&fx);
	printf("parse.tsv: %d passed\n", fx.passed);
	total += fx.passed;
	fx.passed = 0;
	run_convert(&fx);
	printf("convert.tsv: %d passed\n", fx.passed);
	total += fx.passed;
	fx.passed = 0;
	run_invalid(&fx);
	printf("invalid.tsv: %d passed\n", fx.passed);
	total += fx.passed;
	fx.passed = 0;
	run_qualify(&fx);
	printf("qualify.tsv: %d passed\n", fx.passed);
	total += fx.passed;
	fx.passed = 0;
	run_abbreviate(&fx);
	printf("abbreviate.tsv: %d passed\n", fx.passed);
	total += fx.passed;
	fx.passed = 0;
	run_find(&fx);
	printf("find.tsv: %d passed\n", fx.passed);
	total += fx.passed;
	fx.passed = 0;
	run_examples(&fx);
	printf("examples.uri: %d covered\n", fx.passed);
	total += fx.passed;

	printf("%d passed, %d failed\n", total, fx.failed);
	list_release(&fx.parse_urls);
	list_release(&fx.convert_urls);
	list_release(&fx.addresses);
	return fx.failed ? 1 : 0;
}

int main(int argc, char **argv)
{
	const char **args = (const char **)argv;

	if (argc < 2)
		return usage();
	if (!strcmp(argv[1], "parse"))
		return cmd_parse(argc - 2, args + 2);
	if (!strcmp(argv[1], "format"))
		return cmd_format(argc - 2, args + 2);
	if (!strcmp(argv[1], "from"))
		return cmd_from(argc - 2, args + 2);
	if (!strcmp(argv[1], "to"))
		return cmd_to(argc - 2, args + 2);
	if (!strcmp(argv[1], "qualify"))
		return cmd_qualify(argc - 2, args + 2);
	if (!strcmp(argv[1], "abbreviate"))
		return cmd_abbreviate(argc - 2, args + 2);
	if (!strcmp(argv[1], "find"))
		return cmd_find(argc - 2, args + 2);
	if (!strcmp(argv[1], "run-fixtures"))
		return cmd_run_fixtures(argc - 2, args + 2);
	return usage();
}
