# Account for face orientation in the laser heat-flux calculation

The Truchas source tree you're working in is at `/workspace/truchas`, or at `/workspace` itself if that is where the tree is mounted.

## Background

The directed-energy-deposition (DED) head model (`DED_HEAD` namelist, with a `TOOLPATH`) gives the laser irradiance at a point and time. At the moment it can only drive a heat-flux boundary condition through a **scalar** function: the scalar `FUNCTION` type `'DED HEAD LASER'` returns `-irradiance` and is fed into a normal `THERMAL_BC` of `type = 'flux'`. That adapter silently assumes every boundary face it touches has an outward normal pointing in **+z**. On inclined or tilted faces the deposited heat is therefore wrong. The correct normal flux is the laser's flux vector projected onto the face's outward normal.

Fix this so the face orientation is taken into account. Do it by adding a general **vector-valued ("oriented") heat-flux boundary condition** and turning the DED laser source into a **vector function**.

## Requirements

### 1. New thermal boundary condition type `'oriented-flux'`

Add a new `TYPE` value, `'oriented-flux'`, to the `THERMAL_BC` namelist. Match it case-insensitively, the same way the existing types are matched. The new BC prescribes a heat-flux **vector** **q** on the faces of the listed `FACE_SET_IDS`.

New `THERMAL_BC` namelist variables:

| Variable | Type | Meaning |
|---|---|---|
| `VFLUX` | `real`, 3 components | Constant heat-flux vector (qx, qy, qz). |
| `VFLUX_FUNC` | `character` | Name of a vector function defined by a `VFUNCTION` namelist. It is evaluated with the argument (t, x, y, z) and returns the 3 components of **q**. |

You must specify exactly one of the two. These inputs must cause a fatal input error, meaning Truchas terminates abnormally with a non-zero exit status:
- both `VFLUX` and `VFLUX_FUNC` are given;
- `VFLUX` is only partly given (for example `vflux = 1.0, 2.0`);
- neither is given for an `'oriented-flux'` BC.

**Physics / sign convention.** Use the same convention as the existing scalar `'flux'` BC. A positive normal flux means heat **leaving** the domain. Each boundary face covered by the BC contributes

    q · n̂ · A_face

to that face's flux term. Here n̂ is the face's outward unit normal and A_face is the face area. Equivalently, the contribution is q dotted with the face's outward, area-weighted normal. So a face whose outward normal is antiparallel to **q** receives heat, and the tangential part of **q** contributes nothing.

The new BC behaves like the scalar `'flux'` BC in every other respect:
- It may appear in several `THERMAL_BC` namelists.
- It must not overlap faces used by interface conditions or other BCs. Apply the same overlap/consistency checking the scalar flux BC uses.
- It must work with **both** heat-transfer solvers:
  - the standard heat-transfer/species-diffusion solver (used without flow, or with flow but no void);
  - the special heat-transfer solver used when flow and `VOID` material are both present (requires `stepping_method = 'Non-adaptive BDF1'`).

### 2. DED head laser as a vector function

Expose the DED head laser through the `VFUNCTION` namelist as a new type, `TYPE = 'DED-HEAD-LASER'`. Match it case-insensitively, like the other `VFUNCTION` types. It needs no other parameters. This vector function has 3 components. At argument (t, x, y, z) it returns

    q = (0, 0, -I(t, x, y, z))

where I is the DED head's absorbed laser irradiance (`head%laser_irrad(t, [x,y,z])`, the same quantity the scalar adapter used). In other words, the laser flux points in −z. Through an `'oriented-flux'` BC with `VFLUX_FUNC` naming this function, a face with outward unit normal n̂ gets normal flux −I·n̂_z. On a +z-facing face this matches the old behaviour, and on a tilted face it is reduced by the cosine of the tilt.

The old scalar `FUNCTION` type `'DED HEAD LASER'` is superseded by the vector form. You may remove it.

### Example usage

```
&VFUNCTION
  name = 'laser'
  type = 'DED-HEAD-LASER'
/
&THERMAL_BC
  name = 'top'
  type = 'oriented-flux'
  face_set_ids = 6
  vflux_func = 'laser'
/
&THERMAL_BC
  name = 'tilted heater'
  type = 'oriented-flux'
  face_set_ids = 2
  vflux = -3.0, 1.0, 5.0
/
```

## How your work will be judged

A hidden check you cannot read will grade your work. It builds the truchas executable from your tree and runs small steady-state heat-conduction problems on internally generated meshes that have been rotated with the `MESH` `ROTATION_ANGLES`, so the heated boundary faces are inclined. It covers:
- a constant `VFLUX`;
- `VFLUX_FUNC` naming a `VFUNCTION`;
- the `'DED-HEAD-LASER'` vector function;
- both heat-transfer solvers.

The computed cell temperatures are compared with the analytic 1-D steady solution, in which only the normal component q·n̂ enters. The required accuracy is better than 1e-5 absolute. It also checks that each of the three invalid inputs above is rejected with a fatal error. The existing `'flux'`, `'temperature'` and other BC types must keep working unchanged.

## Environment notes

- There is **no internet access**.
- The prebuilt third-party libraries in `/opt/truchas-tpl` are newer than this Truchas revision. Because of that, the stock `/opt/truchas-tools/configure-truchas.sh` fails on this tree (HDF5/Exodus/Chaco discovery), and a few files need small API-compatibility shims to compile against the newer petaca/hypre. If it is present, use the helper `/opt/truchas-tools/compat-build-truchas.sh SRC_TREE WORKDIR`. It copies `SRC_TREE` into `WORKDIR`, applies the shims to the copy only, configures, builds the `truchas_exe` target, and prints the path of the executable on its last line. A rebuild takes roughly 20 s. The grader builds your tree in the same way, so don't make changes that need different build configuration.
- In that build the Chaco partitioner is a stub. Run the executable directly on one rank, for example `t-linux.x86_64.gnu -o:outdir input.inp`. Output goes to `outdir/<input>.h5`.
