/* Statement-taking kernel macros spatch cannot parse on its own */
#define scoped_guard(_name, args...) if (1)
#define scoped_cond_guard(_name, _fail, args...) if (1)
