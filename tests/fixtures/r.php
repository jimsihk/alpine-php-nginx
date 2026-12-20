<?php
header('Content-Type: text/plain; charset=utf-8');
echo 'custom-router-ok:' . ($_GET['route'] ?? 'missing');
