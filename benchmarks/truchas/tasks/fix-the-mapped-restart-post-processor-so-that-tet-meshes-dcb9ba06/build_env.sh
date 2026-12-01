#!/bin/bash
# Installs a standalone build helper for the write_restart post-processor.
# The CMake configure for this (2017-era) Truchas tree does not work against the
# container's prebuilt TPL stack, so this helper compiles just the sources the
# write_restart tool needs and links them against /opt/truchas-tpl.
set -euo pipefail
DEST=/opt/truchas-tools
[[ -w $DEST ]] || DEST=/usr/local/bin
cat > "$DEST/build-write-restart.sh" <<'EOF'
#!/bin/bash
# usage: build-write-restart.sh [SOURCE_ROOT] [OUT_DIR]
#   SOURCE_ROOT defaults to $TRUCHAS_SOURCE_DIR or /workspace (must contain src/tools/post_processors)
#   OUT_DIR     defaults to /tmp/write-restart-build; the executable is OUT_DIR/write_restart
set -euo pipefail
ROOT=${1:-${TRUCHAS_SOURCE_DIR:-/workspace}}
[[ -d $ROOT/src/tools/post_processors ]] || { [[ -d $ROOT/truchas/src/tools/post_processors ]] && ROOT=$ROOT/truchas; }
[[ -d $ROOT/src/tools/post_processors ]] || { echo "not a Truchas source tree: $ROOT" >&2; exit 1; }
B=${2:-/tmp/write-restart-build}
TPL=${TRUCHAS_TPL_DIR:-/opt/truchas-tpl}
S=$ROOT/src
rm -rf "$B"; mkdir -p "$B/danu" "$B/mod" "$B/obj"
cp "$S"/packages/danu/src/*.c "$S"/packages/danu/src/*.h "$S"/packages/danu/src/*.f90 "$B/danu/"
sed -i 's/^ hid_t danu_data_read_int(/ herr_t danu_data_read_int(/; s/^hid_t danu_data_read_strings/herr_t danu_data_read_strings/' "$B/danu/dataset.c"
sed -i 's/^hid_t danu_link_create_/herr_t danu_link_create_/' "$B/danu/link.c"
sed -i 's/^hid_t mesh_create_coordinates/herr_t mesh_create_coordinates/; s/^herr_t mesh_create_connectivity/hid_t  mesh_create_connectivity/' "$B/danu/mesh.c"
for f in attribute dataset error file group h5_error h5_object danu_xdmf_mesh link linked_list memory slab utils mesh \
         non-series_data probes offset output series_data series_group simulation \
         fort_error fort_transpose fort_hid fort_strings fort_file fort_output fort_attribute fort_group fort_mesh \
         fort_sim fort_non-series fort_series-group fort_series-data fort_probes; do
  gcc-11 -O1 -w -DH5_USE_18_API -I"$B/danu" -I"$TPL/include" -I/usr/lib/x86_64-linux-gnu/openmpi/include \
    -c "$B/danu/$f.c" -o "$B/obj/danu_$f.o"
done
FC="gfortran-11 -O1 -ffree-line-length-none -fimplicit-none -fallow-invalid-boz -J$B/mod -I$B/mod -I$S/tools/post_processors"
$FC -w -c "$B/danu/module_danu_iface.f90" -o "$B/obj/f_danu_iface.o"
$FC -w -c "$B/danu/module_danu.f90" -o "$B/obj/f_danu.o"
for f in truchas/utilities/kinds.F90 truchas/utilities/string_utilities.F90 truchas/utilities/permutations.F90 \
         truchas/exodus/exodus_c_binding.F90 truchas/exodus/exodus_mesh_type.F90 truchas/exodus/exodus_file_type.F90 \
         truchas/exodus/exodus_mesh_io.F90 truchas/grid_mapping/gm_mesh_type.F90 truchas/grid_mapping/grid_mapping_utils.F90 \
         truchas/grid_mapping/hpsort.F90 truchas/grid_mapping/overlap_module.F90 truchas/grid_mapping/grid_mapping_module.F90 \
         tools/post_processors/f90_assert.F90 tools/post_processors/h5out_type.F90 tools/post_processors/mapped_restart.F90 \
         tools/post_processors/write_restart.F90; do
  $FC -c "$S/$f" -o "$B/obj/f_$(basename "$f" .F90).o"
done
OMPI_FC=gfortran-11 OMPI_CC=gcc-11 mpif90 -o "$B/write_restart" "$B"/obj/*.o -L"$TPL/lib" -Wl,-rpath,"$TPL/lib" \
  -lexodus -lnetcdf -ltruchas-hdf5_hl -ltruchas-hdf5
echo "built $B/write_restart"
EOF
chmod +x "$DEST/build-write-restart.sh"
echo "installed $DEST/build-write-restart.sh"
