<?php
// Relevant switch from glpi-project/glpi tag 12.0.3, GPL-3.0-or-later.
// https://github.com/glpi-project/glpi/blob/12.0.3/src/Glpi/System/Requirement/DbEngine.php
switch ($server) {
    case 'MariaDB':
        $min_version = '10.11';
        break;
    case 'MySQL':
    default:
        $min_version = '8.0';
        break;
}
