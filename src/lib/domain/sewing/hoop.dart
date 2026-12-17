/// The three hoops that come with the artista 180's embroidery module.
///
/// The sizes are the sewing fields, in 0.1 mm: how far the module will move
/// each hoop, which is a little different from the size it is sold under. They
/// are the numbers the module's firmware (3.01) sends the machine when it has
/// found which hoop is fitted, and a stitch outside them is refused.
enum Hoop {
  large(1550, 2600),
  medium(1000, 1300),
  small(600, 400);

  const Hoop(this.width, this.height);

  final int width;
  final int height;

  /// The next hoop for a button that goes round all three.
  Hoop get next => values[(index + 1) % values.length];
}
