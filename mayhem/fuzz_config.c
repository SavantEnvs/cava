/*
 * libFuzzer harness for cava's config loader: load_config() is what `cava -p <file>` calls.
 * The fuzz input is the INI config file. It exercises iniparser loading, every section/key
 * parser in config.c, theme lookup (color:theme), colour/gradient validation, the [eq]
 * section and validate_config().
 *
 * State kept across inputs, on purpose: a scratch config home (XDG_CONFIG_HOME) created once
 * in LLVMFuzzerInitialize. load_config writes the default shader/theme files there only when
 * they are missing or empty, so after the first input it is effectively read-only and every
 * input sees the same directory contents.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "config.h"

static char cfg_path[PATH_MAX];

int LLVMFuzzerInitialize(int *argc, char ***argv) {
    (void)argc;
    (void)argv;
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp)
        tmp = "/tmp";
    char dir[PATH_MAX];
    snprintf(dir, sizeof(dir), "%s/cava-fuzz-XXXXXX", tmp);
    if (!mkdtemp(dir))
        abort();
    setenv("XDG_CONFIG_HOME", dir, 1);
    snprintf(cfg_path, sizeof(cfg_path), "%s/input.conf", dir);
    return 0;
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    FILE *f = fopen(cfg_path, "wb");
    if (!f)
        abort();
    if (size)
        fwrite(data, 1, size, f);
    fclose(f);

    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s", cfg_path);
    struct config_params p;
    memset(&p, 0, sizeof(p));
    struct error_s err;
    memset(&err, 0, sizeof(err));

    load_config(path, &p, &err);
    free_config(&p);
    return 0;
}
