# hello

The smallest useful Shanhai service: a text route and a JSON route with a path
parameter. An unmatched path gets the framework's automatic `404`.

```
moon run examples/hello --target native
curl localhost:8080/
curl localhost:8080/users/7
```
