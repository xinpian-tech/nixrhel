#include <getopt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "identity.h"

static const char flags[] = "snrvmpio";
static const char *const fields[] = {
    "Linux", "nixrhel", KERNEL_RELEASE, KERNEL_VERSION,
    "x86_64", "x86_64", "x86_64", "GNU/Linux"
};

enum { HELP = 256, VERSION };
static const struct option options[] = {
    {"all", no_argument, NULL, 'a'},
    {"kernel-name", no_argument, NULL, 's'},
    {"nodename", no_argument, NULL, 'n'},
    {"kernel-release", no_argument, NULL, 'r'},
    {"kernel-version", no_argument, NULL, 'v'},
    {"machine", no_argument, NULL, 'm'},
    {"processor", no_argument, NULL, 'p'},
    {"hardware-platform", no_argument, NULL, 'i'},
    {"operating-system", no_argument, NULL, 'o'},
    {"help", no_argument, NULL, HELP},
    {"version", no_argument, NULL, VERSION},
    {NULL, 0, NULL, 0}
};

int main(int argc, char **argv)
{
    unsigned selected = 0;
    int option;

    while ((option = getopt_long(argc, argv, "asnrvmpio", options, NULL)) != -1) {
        if (option == HELP) {
            puts("Usage: uname [OPTION]...\n"
                 "Print the configured nixrhel identity (default: -s).\n"
                 "  -a, --all                print all fields\n"
                 "  -s, --kernel-name        -n, --nodename\n"
                 "  -r, --kernel-release     -v, --kernel-version\n"
                 "  -m, --machine            -p, --processor\n"
                 "  -i, --hardware-platform  -o, --operating-system");
            return EXIT_SUCCESS;
        }
        if (option == VERSION) {
            puts("nixrhel uname 1");
            return EXIT_SUCCESS;
        }
        if (option == '?')
            return EXIT_FAILURE;
        if (option == 'a')
            selected = (1u << (sizeof(flags) - 1)) - 1;
        else
            selected |= 1u << (strchr(flags, option) - flags);
    }

    if (optind != argc) {
        fprintf(stderr, "uname: unexpected operand: %s\n", argv[optind]);
        return EXIT_FAILURE;
    }
    if (selected == 0)
        selected = 1;

    const char *separator = "";
    for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); ++i) {
        if (selected & (1u << i)) {
            printf("%s%s", separator, fields[i]);
            separator = " ";
        }
    }
    return putchar('\n') == EOF ? EXIT_FAILURE : EXIT_SUCCESS;
}
