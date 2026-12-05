#ifndef GIT_URL_H
#define GIT_URL_H

/*
 * Parse, print and convert git: URLs, as draft-git-uri-scheme.md
 * describes them.
 *
 * A git: URL names a repository, an object in it, or a path in it:
 *
 *   git:<rev>[:<path>]             in the current repository
 *   git:+/<path>                   a path at HEAD in the current repository
 *   git:///<repo>[/-/<rev>[:<path>] | /+/<path>]
 *                                  a local repository by its path
 *   git://<host>[:<port>]/<repo>[/-/<rev>[:<path>] | /+/<path>]
 *                                  a remote repository
 *
 * followed by hints in the query (?action=reveal&branch=main) and a line
 * anchor in the fragment (#L42, #L10-L20).
 *
 * The library parses and converts but never resolves: finding the object a
 * URL names is the job of the code that opens it (in git itself,
 * repo_get_oid_with_context()).
 *
 * Conventions, as in git:
 *
 *  - A struct is set up with its _init() function before first use.
 *    _release() frees what it owns without making it usable again, and
 *    _clear() releases it and initialises it again.
 *
 *  - Functions that can fail return 0 on success and -1 on failure.  If
 *    the caller passes a struct git_url_error, its message says why; the
 *    caller releases it with git_url_error_release().
 *
 *  - Strings returned through a char ** are allocated with malloc() and
 *    belong to the caller, who frees them with free().
 *
 *  - The library dies with abort() when it is out of memory, as git's
 *    xmalloc() does.
 */

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Which repository a git: URL names, chosen by its authority. */
enum git_url_form {
	GIT_URL_CURRENT = 0,	/* git:<object>, no authority */
	GIT_URL_LOCAL,		/* git:///path, an empty authority */
	GIT_URL_REMOTE		/* git://host[:port]/path */
};

/*
 * What follows the repository.  In the current-repository form no
 * separator is written, but the one that would be is recorded: OBJECT for
 * git:<rev>[:<path>] and PATH for git:+/<path>.  NONE means the URL names
 * only the repository.
 */
enum git_url_separator {
	GIT_URL_SEP_NONE = 0,
	GIT_URL_SEP_OBJECT,	/* /-/<rev>[:<path>] */
	GIT_URL_SEP_PATH	/* /+/<path>, a path at HEAD */
};

/* Whether the revision is a range, and which. */
enum git_url_range {
	GIT_URL_RANGE_NONE = 0,
	GIT_URL_RANGE_TWO_DOT,		/* A..B */
	GIT_URL_RANGE_THREE_DOT		/* A...B */
};

/* The web hosts a git: URL converts to and from. */
enum git_url_host {
	GIT_URL_HOST_GITHUB = 0,
	GIT_URL_HOST_GITLAB,
	GIT_URL_HOST_GITILES
};

/* A hint from the query, percent-decoded.  A hint without '=' has "". */
struct git_url_param {
	char *name;
	char *value;
};

/*
 * A parsed git: URL.  Every string is percent-decoded and NULL when the
 * URL doesn't have that part.
 */
struct git_url {
	/* The host, lowercased; an IPv6 address keeps its brackets. */
	char *host;

	/* The repository path, e.g. "/team/app".  NULL in the current form. */
	char *repo;

	/* The revision after /-/ (or after git:), e.g. "v1.0...main". */
	char *rev;

	/*
	 * The path after /+/ or after <rev>:, e.g. "src/roman.c".  A path
	 * ending in '/', e.g. "src/", is a folder; without one it is a file.
	 */
	char *path;

	/* The hints in the query, in the order written. */
	struct git_url_param *params;
	size_t params_nr;
	size_t params_alloc;

	/* The port, or 0 when there is none. */
	unsigned int port;

	/* The line anchor: #L<line_start>, or #L<line_start>-L<line_end>. */
	unsigned long line_start;	/* 0 when there is no anchor */
	unsigned long line_end;		/* 0 unless it is a range */

	enum git_url_form form;
	enum git_url_separator separator;
	enum git_url_range range;
};

/* Why a function failed. */
struct git_url_error {
	char *message;	/* strbuf in git; NULL until an error is set */
};

void git_url_init(struct git_url *url);
void git_url_release(struct git_url *url);
void git_url_clear(struct git_url *url);

void git_url_error_init(struct git_url_error *err);
void git_url_error_release(struct git_url_error *err);

/*
 * Parse the git: URL in `str` into `url`, which must have been
 * initialised; what it held before is cleared.  On failure `url` is left
 * initialised and empty.
 */
int git_url_parse(struct git_url *url, const char *str,
		  struct git_url_error *err);

/*
 * Print `url` as a normalised git: URL into a new string in `*out`.  It
 * fails if `url` (perhaps filled in by hand) isn't a valid git: URL.
 */
int git_url_format(const struct git_url *url, char **out,
		   struct git_url_error *err);

/* The value of the first hint called `name`, or NULL. */
const char *git_url_param(const struct git_url *url, const char *name);

/*
 * Make the git: URL of the repository a clone address names, as git
 * accepts them: https://, ssh://, git://, file://, git+https:// and
 * friends, scp-style [user@]host:path, and absolute paths.  The user,
 * transport, port, ".git" and trailing "/" are dropped.  An npm-style
 * fragment, git+https://host/app.git#v1.0, names a revision.
 */
int git_url_from_clone(struct git_url *url, const char *address,
		       struct git_url_error *err);

/*
 * Make the git: URL a GitHub, GitLab or gitiles web URL names; any other
 * address is taken as a clone address, as by git_url_from_clone().
 *
 * `default_branch`, if not NULL, is the remote's HEAD: a file or folder
 * on it becomes a /+/ path.  A tree page, or a path ending in '/', is a
 * folder, and its git: path ends in '/'.  A web URL can't show where a
 * branch with '/' in it ends, so the longest of the `refs_nr` short ref
 * names in `refs` ("main", "release/2.0", "v1.0") that matches is taken
 * as the revision, and otherwise its first segment is.
 */
int git_url_from_web(struct git_url *url, const char *address,
		     const char *default_branch,
		     const char *const *refs, size_t refs_nr,
		     struct git_url_error *err);

/*
 * Print the web page of a remote git: URL on `host` into `*out`.  A /+/
 * path on GitLab names `default_branch`, which it then needs; GitHub and
 * gitiles name HEAD.  A path ending in '/' is a folder, on GitHub's and
 * GitLab's tree page; without one it is a file, on their blob page.
 *
 * A revision of 7 to 64 hex digits is shown as a commit, unless one of
 * the `refs_nr` short ref names in `refs`, the clone's, is exactly that
 * revision: then it is a ref, shown as its tree.
 */
int git_url_to_web(const struct git_url *url, enum git_url_host host,
		   const char *default_branch,
		   const char *const *refs, size_t refs_nr,
		   char **out, struct git_url_error *err);

/*
 * Print an address git can clone the repository of `url` from:
 * https://<host>/<path>.git for every remote host, since git:// is
 * unauthenticated and rarely served (gitiles hosts, *.googlesource.com,
 * without ".git"), and the path of a local repository.
 */
int git_url_to_clone(const struct git_url *url, char **out,
		     struct git_url_error *err);

/*
 * Make `out` the git: URL that names what `url` does, in the repository
 * `repo` names, e.g. git:45ae551 in git://github.com/alfwatt/pantheon is
 * git://github.com/alfwatt/pantheon/-/45ae551.  Only a URL in the current form
 * changes: one that already names its repository is copied as it is.
 * `repo` must name a repository; what it names in it, and its hints and
 * anchor, are ignored.  `out` may be `url` or `repo`.
 */
int git_url_qualify(struct git_url *out, const struct git_url *url,
		    const struct git_url *repo, struct git_url_error *err);

/*
 * Print the short form of `url` into `*out`, to show as a link's text in
 * prose while the link goes to `url` itself: the current form, with a full
 * SHA (40 or 64 hex digits, and either end of a range) cut to `abbrev`
 * digits, or 7 when `abbrev` is 0, and without hints.  The path and the
 * line anchor are kept.  So git://github.com/alfwatt/pantheon/-/45ae551…:a.md
 * is git:45ae551:a.md.  A URL that names only a repository has no short
 * form, and prints in full.
 */
int git_url_abbreviate(const struct git_url *url, size_t abbrev, char **out,
		       struct git_url_error *err);

/*
 * Find the first git: URL in the `len` bytes of `text`, as prose writes
 * them: "git:" at the start of a word, up to whitespace, a quote, or a
 * character a URL can't have, without trailing punctuation: any of
 * ".,;:!?'*", a ")" it doesn't open, a possessive "'s" (git:main's is
 * git:main), and a "_" when "_" comes just before "git:".  '[' and ']' can
 * only be in an IPv6 host.  A prose range, git:3ebb52b..git:c3a3707, is one
 * match, for the URL git:3ebb52b..c3a3707; that is so only in the
 * revision, and elsewhere "..git:" ends the match, so git:main:a..git:b.txt
 * finds git:main:a.  Text that starts like a git: URL but doesn't parse,
 * e.g. "git:" alone, is skipped.
 *
 * Returns 1 and sets `*start` and `*end` to the offsets of the match and
 * `url` to the URL, or returns 0 when there is none.  `url` must have been
 * initialised.
 */
int git_url_find(const char *text, size_t len, size_t *start, size_t *end,
		 struct git_url *url);

#ifdef __cplusplus
}
#endif

#endif /* GIT_URL_H */
