# Generate a Truchas input deck from a list of templates

Truchas ships a Python helper package under `src/python/truchas/`. Its
`TruchasEnvironment` class has a method

```python
generate_input_deck(self, replacements, template_filename(s), output_filename)
```

Right now it takes one template file. It reads the template line by line,
applies Python format-string substitution to each line (`line.format(**replacements)`,
so `{sigma}`, `{sigma:.2e}` and `{{`/`}}` escapes all work the usual way), and
writes the result to `output_filename`. The template and output filenames are
both resolved relative to the environment's input directory (`self._input_dir`),
not the current working directory.

Add the ability to generate one Truchas input deck from a **list of templates**.

## Required behaviour

The second positional argument (the template argument) must accept either:

1. **A single filename (`str`)**: behaviour stays as it is today. The output
   contains that template's substituted contents.
2. **A list of filenames (`list` of `str`)**: each template is read in the
   order given, format substitution is applied to it using the same
   `replacements` dict, and the substituted contents are concatenated in that
   order into the single output file. The list may have one element, and the
   same template may appear more than once (it is then emitted once for each
   occurrence).

Further requirements:

- Callers may pass the template argument positionally, so keep it as the
  second positional parameter. `replacements` stays first and `output_filename`
  stays third.
- All filenames, both templates and output, are still resolved relative to the
  input directory.
- Adjacent templates must not run together. If a template does not end in a
  newline, the next template's first line must still start on a new line of
  its own. It is up to you whether you put blank lines between templates or
  have a trailing newline at the end of the file. Blank lines and trailing
  whitespace are not significant.
- Except for those blank lines between templates, the output must contain
  every substituted template line exactly once per occurrence, in order. Do
  not add headers, comments, or other extra content.
- The output file is (re)created on every call. Anything already in an
  existing output file must be discarded, not appended to. Calling the method
  twice must not pile up content.
- Keys in `replacements` that no template uses are ignored, as they are today.
- Update the method's docstring to say that a list of template filenames is
  accepted.

## Constraints

- You have no internet access.
- Your work will be graded by a hidden check that you cannot read. It calls
  the method directly on small template files that you have not seen. It does
  not need a Truchas build.
