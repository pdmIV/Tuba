#include "FlowStem.h"
#include "runtime/api.h"
#include "src_c/stem_UTF_8_english.h"
#include "src_c/stem_UTF_8_french.h"
#include "src_c/stem_UTF_8_spanish.h"
#include "src_c/stem_UTF_8_italian.h"
#include "src_c/stem_UTF_8_portuguese.h"
#include "src_c/stem_UTF_8_german.h"
#include "src_c/stem_UTF_8_russian.h"
#include <string.h>

// Per-call environments keep Swift's concurrent ranking and learning independent.
struct algorithm {
    struct SN_env *(*create)(void);
    int (*stem)(struct SN_env *);
    void (*close)(struct SN_env *);
};
#define ALGORITHM(name) { name##_UTF_8_create_env, name##_UTF_8_stem, name##_UTF_8_close_env }
static const struct algorithm algorithms[] = {
    ALGORITHM(english), ALGORITHM(french), ALGORITHM(spanish), ALGORITHM(italian),
    ALGORITHM(portuguese), ALGORITHM(german), ALGORITHM(russian)
};

int tuba_stem(int language, const unsigned char *input, int size, unsigned char *output, int capacity) {
    if (language < 0 || language >= (int)(sizeof(algorithms)/sizeof(algorithms[0])) || size <= 0) return -1;
    const struct algorithm *algorithm = &algorithms[language];
    struct SN_env *env = algorithm->create();
    if (!env) return -1;
    int len = -1;
    if (SN_set_current(env, size, input) >= 0 && algorithm->stem(env) >= 0 && env->l > 0 && env->l <= capacity) {
        len = env->l;
        memcpy(output, env->p, len);
    }
    algorithm->close(env);
    return len;
}
