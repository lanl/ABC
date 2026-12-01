# Simplify internal heat/species_transport physics flags

The Truchas source tree is in the current workspace. Truchas currently has three
mutually exclusive logical flags in the `PHYSICS` input namelist (and in the
corresponding internal module variables) that select the heat/species diffusion
transport kernel:

- `HEAT_TRANSPORT` — heat conduction only (diffusion solver system type `thermal`)
- `SPECIES_TRANSPORT` — species diffusion only (system type `species`)
- `HEAT_SPECIES_TRANSPORT` — coupled heat conduction + species diffusion
  (system type `thermal+species`)

The third flag is redundant. Remove it and let the coupled problem be requested
by enabling **both** `HEAT_TRANSPORT` and `SPECIES_TRANSPORT`.

## Required behaviour

1. `HEAT_SPECIES_TRANSPORT` no longer exists anywhere — not as a `PHYSICS`
   namelist variable and not as an internal flag/variable in the Fortran
   sources. An input deck that still sets `heat_species_transport` in `&PHYSICS`
   must be rejected as a namelist read error (fatal input error), as for any
   unknown namelist variable.
2. The old check that "at most one of HEAT_TRANSPORT, SPECIES_TRANSPORT,
   HEAT_SPECIES_TRANSPORT can be enabled" must go: enabling both
   `HEAT_TRANSPORT` and `SPECIES_TRANSPORT` is now valid and must not produce
   an error.
3. After the `PHYSICS` namelist is read, the diffusion-solver configuration
   (`ds_enabled`, `system_type`, `num_species` in module
   `diffusion_solver_data`) must be:

   | HEAT_TRANSPORT | SPECIES_TRANSPORT | ds_enabled | system_type         | num_species         |
   |---|---|---|---|---|
   | true  | true  | true  | `'thermal+species'` | `NUMBER_OF_SPECIES` |
   | true  | false | true  | `'thermal'`         | 0 (unchanged default, even if `NUMBER_OF_SPECIES` is given) |
   | false | true  | true  | `'species'`         | `NUMBER_OF_SPECIES` |
   | false | false | false | (not used)          | (not used)          |

4. Whenever `SPECIES_TRANSPORT` is enabled (alone or together with heat
   transport), `NUMBER_OF_SPECIES` must be > 0; otherwise this remains a fatal
   `PHYSICS` input error.
5. Every other consumer of the removed flag (property checks, boundary-condition
   and restart initialization, Danu/HDF5 output, gap-element output, etc.) must
   keep behaving exactly as before for pure-thermal, pure-species and coupled
   runs: wherever heat-transfer behaviour used to be triggered by "heat transport
   or coupled", it is now triggered by `heat_transport`; wherever species
   behaviour used to be triggered by "species transport or coupled", it is now
   triggered by `species_transport`. Simulation results must not change.
6. Update the regression test input decks that used the removed flag
   (`test/ds3/ds3.inp`, `test/ds6/ds6.inp`) to the two-flag form, keeping their
   `NUMBER_OF_SPECIES` values (1 and 2 respectively).

Keep the public interface of the PHYSICS namelist reader (`PHYSICS_INPUT(lun)`
in `physics_input_module`) unchanged, and do not make that module depend on
any additional modules beyond those it already uses.

## Notes

- There is no internet access.
- Your work will be graded by a hidden automated check that you cannot read. It
  exercises the PHYSICS namelist handling with various flag combinations
  (including the ds3/ds6 decks and a deck using the obsolete flag) and checks
  that the removed flag is no longer referenced in the Fortran sources.
