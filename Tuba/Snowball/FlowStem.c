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

#ifndef _WIN32
#include <pthread.h>
#include <stdlib.h>
#endif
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

// One mutable environment per algorithm per OS thread. No Swift suspension
// occurs inside this call. Fall back to a temporary environment on TLS failure.
#ifndef _WIN32
#define N_ALGORITHMS (sizeof(algorithms)/sizeof(algorithms[0]))
static pthread_key_t key;
static pthread_once_t once = PTHREAD_ONCE_INIT;
static int available;
static void release_stemmers(void *ptr) {
    struct SN_env **slots = ptr;
    for (size_t i = 0; i < N_ALGORITHMS; ++i)
        if (slots[i]) algorithms[i].close(slots[i]);
    free(slots);
}
static void prepare_key(void) {
    available = pthread_key_create(&key, release_stemmers) == 0;
}
static struct SN_env **thread_slots(void) {
    if (pthread_once(&once, prepare_key) || !available) return NULL;
    struct SN_env **slots = pthread_getspecific(key);
    if (!slots) {
        slots = calloc(N_ALGORITHMS, sizeof(*slots));
        if (slots && pthread_setspecific(key, slots)) { free(slots); return NULL; }
    }
    return slots;
}
#endif

int tuba_stem(int language, const unsigned char *input, int size, unsigned char *output, int capacity) {
    if (language < 0 || language >= (int)(sizeof(algorithms)/sizeof(algorithms[0])) || size <= 0) return -1;
    const struct algorithm *algorithm = &algorithms[language];
    struct SN_env **slots = NULL;
#ifndef _WIN32
    slots = thread_slots();
#endif
    struct SN_env *env = slots ? slots[language] : NULL;
    if (!env) env = algorithm->create();
    if (!env) return -1;
    int len = -1;
    if (SN_set_current(env, size, input) >= 0 && algorithm->stem(env) >= 0 && env->l > 0 && env->l <= capacity) {
        len = env->l;
        memcpy(output, env->p, len);
    }
    if (slots) slots[language] = len > 0 ? env : NULL;
    if (!slots || len < 0) algorithm->close(env);
    return len;
}
