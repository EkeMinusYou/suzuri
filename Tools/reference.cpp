#include <llama.h>
#include <algorithm>
#include <cstdio>
#include <cstring>

int main(int argc, char **argv) {
    if (argc != 3) return 1;
    llama_backend_init();
    auto m = llama_model_load_from_file(argv[1], llama_model_default_params());
    if (!m) return 2;
    auto p = llama_context_default_params();
    p.n_ctx = 256;
    p.n_threads = p.n_threads_batch = 1;
    auto c = llama_init_from_model(m, p);
    llama_token t[256];
    int n = llama_tokenize(llama_model_get_vocab(m), argv[2], strlen(argv[2]), t, 256, false, false);
    if (n <= 0) return 3;
    for (int i=0; i<n; ++i) printf("%d ", t[i]);
    puts("");
    for (int i=n; i<256; ++i) {
        for(int j=0;j<n;j++) if (llama_decode(c, llama_batch_get_one(t+j, 1))) return 4;
        float *l = llama_get_logits_ith(c, -1);
        t[0] = std::max_element(l,l+6000)-l;
        printf("%d %.6f\n", t[0], l[t[0]]);
        if (t[0]==3) break;
        n=1;
    }
    llama_free(c);
    llama_model_free(m);
}
